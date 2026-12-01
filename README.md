# MERN + Python ETL: DevOps Teknik Case Çözümü

Bu repo, case dokümanında ([`DevOps_Teknik_Case_TR.docx`](DevOps_Teknik_Case_TR.docx)) verilen MERN uygulamasının ve Python ETL'in analiz edilip düzeltilmiş, container'a alınmış ve Kubernetes'e (k3s) Helm ile kurulmuş halidir.

| Doküman | İçerik |
| --- | --- |
| [`docs/architecture.md`](docs/architecture.md) | Mimari diyagram (Mermaid kaynağı), istek akışı, ağ politikaları |
| [`docs/findings.md`](docs/findings.md) | Bulunan 24 sorun, önem seviyesi, etkisi, çözümü, kapsam dışı bırakılanlar |
| [`docs/ci-cd.md`](docs/ci-cd.md) | Pipeline aşamaları, kapılar, GitHub tarafı kurulum |
| [`docs/monitoring.md`](docs/monitoring.md) | Loglar, metrikler, alarmlar ve ölçülmüş alarm kanıtı |
| [`docs/backup-restore.md`](docs/backup-restore.md) | Backup/restore runbook'u, RPO/RTO, uçtan uca test sonucu |
| [`CASE_SONU_CEVAPLARI.md`](CASE_SONU_CEVAPLARI.md) | Case sonu soruları |
| [`TESLIM_KANITLARI.md`](TESLIM_KANITLARI.md) | Ekran görüntüleri ve açıklamaları |

Orijinal başlangıç kodu `1b3e06f` commit'inde duruyor; yapılan bütün değişiklikler `git diff 1b3e06f` ile görülebilir.

---

## İçindekiler

1. [Mimari](#1-mimari)
2. [Repo yapısı](#2-repo-yapısı)
3. [Ön koşullar](#3-ön-koşullar)
4. [Kurulum](#4-kurulum)
5. [Docker Compose ile yerel çalıştırma](#5-docker-compose-ile-yerel-çalıştırma)
6. [Test](#6-test)
7. [Deployment](#7-deployment)
8. [Rollback](#8-rollback)
9. [ETL](#9-etl)
10. [Backup ve restore](#10-backup-ve-restore)
11. [Logging, monitoring ve alarmlar](#11-logging-monitoring-ve-alarmlar)
12. [Güvenlik ve secret yönetimi](#12-güvenlik-ve-secret-yönetimi)
13. [Temizlik](#13-temizlik)
14. [Troubleshooting](#14-troubleshooting)
15. [Bilinen sınırlamalar](#15-bilinen-sınırlamalar)

---

## 1. Mimari

```mermaid
flowchart LR
  user(["Tarayıcı"]) -->|"http://mern.local"| traefik["Traefik Ingress<br/>(tek dış erişim noktası)"]
  traefik --> fe["frontend ×2<br/>nginx: SPA + /api proxy"]
  fe -->|"/api"| be["backend ×2–4 (HPA)<br/>Express"]
  be --> mg[("MongoDB StatefulSet<br/>PVC 2Gi")]
  etl["ETL CronJob<br/>her saat :00"] --> mg
  etl -->|"HTTPS"| gh["GitHub API"]
  bk["Backup CronJob<br/>her saat :30"] --> mg
  bk --> bpvc[("Yedek PVC")]
  prom["Prometheus / Alertmanager / Grafana"] -.->|"/metrics"| be
```

- **Ortam:** Windows 11 üzerinde WSL2 (Ubuntu 24.04) içinde tek node'lu **k3s v1.37.2**. Aynı script'ler normal bir Ubuntu 24.04 VM'de de çalışıyor.
- **Paketleme:** Tek bir Helm chart: [`infra/helm/mern-stack`](infra/helm/mern-stack). Namespace `mern`, release `mern`.
- **Dış erişim:** Sadece Traefik ingress'i (80 portu, host `mern.local`). Diğer bütün Service'ler `ClusterIP` ya da headless.
- **İzleme:** `monitoring` namespace'inde kube-prometheus-stack; uygulama alarmları chart'ın içinde.

Ayrıntılı diyagramlar ve bir isteğin adım adım yolu: [`docs/architecture.md`](docs/architecture.md).

## 2. Repo yapısı

```
mern-project/
  client/            React (CRA) + nginx; Dockerfile, nginx/default.conf.template, Jest + Cypress testleri
  server/            Express API; Dockerfile, node --test testleri
python-project/      GitHub → MongoDB ETL; Dockerfile, pytest testleri
docker-compose.yml   Yerel doğrulama için tüm yığın
infra/
  setup/             Node hazırlığı: setup-node.sh (Docker, k3s, Helm), .wslconfig örneği, hosts script'i
  helm/mern-stack/   Uygulama chart'ı (frontend, backend, mongo, etl, backup, NetworkPolicy, alarmlar)
  scripts/           build-images, deploy, create-secrets, rotate-mongo-password, mongo-backup, backup-restore-demo
  monitoring/        kube-prometheus-stack kurulumu ve alarm demo script'i
.github/             GitHub Actions pipeline'ı, Dependabot
docs/                Mimari, bulgular, CI/CD, monitoring, backup-restore, ekran görüntüleri
```

## 3. Ön koşullar

| | Sürüm | Not |
| --- | --- | --- |
| Windows 11 + WSL2 | WSL 2.x | Ya da doğrudan bir Ubuntu 24.04 VM (bu durumda WSL adımlarını atla) |
| Ubuntu | 24.04 | systemd açık olmalı (WSL'deki Ubuntu 24.04'te varsayılan olarak açık) |
| RAM / CPU | en az 6 GB / 4 çekirdek | İzleme yığınıyla birlikte toplam kullanım ~3 GB |
| Docker Engine | 29.x | `setup-node.sh` kuruyor |
| k3s | v1.37.2+k3s1 | `setup-node.sh` kuruyor (sürüm sabit) |
| Helm | v3.21.0 | `setup-node.sh` kuruyor (checksum doğrulamalı) |
| jq, openssl, curl | | `setup-node.sh` kuruyor |

Sadece Docker Compose ile denemek için Docker yeterli (bkz. [§5](#5-docker-compose-ile-yerel-çalıştırma)).

## 4. Kurulum

### 4.1 WSL2 hazırlığı (Windows, bir kez)

```powershell
wsl --install -d Ubuntu-24.04
copy infra\setup\wslconfig.example $env:UserProfile\.wslconfig
wsl --shutdown
```

[`wslconfig.example`](infra/setup/wslconfig.example) WSL'e 6 GB RAM / 4 CPU veriyor ve **cgroup v2'yi zorunlu kılıyor**. k3s 1.35 ve sonrası cgroup v1 üzerinde çalışmayı reddediyor.

> **WSL'in boşta kapanması.** WSL, açık bir oturum kalmadığında dağıtımı bir süre sonra kapatıyor; bu da k3s'i ve içindeki her şeyi (CronJob'lar dahil) durduruyor. Sistemin arka planda çalışmaya devam etmesi için bir PowerShell penceresinde şunu çalışır halde bırak:
> ```powershell
> wsl -d Ubuntu-24.04 --exec sleep infinity
> ```
> Pencere açık kalmasın istersen gizli olarak başlat:
> ```powershell
> Start-Process wsl -ArgumentList '-d','Ubuntu-24.04','--exec','sleep','infinity' -WindowStyle Hidden
> ```

### 4.2 Node hazırlığı (Ubuntu içinde)

```bash
git clone <repo-url> ~/devops-case && cd ~/devops-case
sudo ./infra/setup/setup-node.sh "$USER"
exec bash -l        # docker grubu ve KUBECONFIG için yeni shell
kubectl get nodes   # Ready olmalı
```

[`setup-node.sh`](infra/setup/setup-node.sh) idempotent; tekrar çalıştırmak güvenli. Yaptıkları:
- Docker Engine'i resmi apt deposundan kurar.
- WSL'de Windows PATH'inin eklenmesini kapatır (aksi halde Docker Desktop'ın `docker.exe`'si ya da `kubectl.exe` araya girebiliyor).
- `/etc/rancher/k3s/config.yaml` yazar ve k3s'i sabit sürümle kurar. Bu config'de **WSL'e özgü bir düzeltme** var: k8s 1.37'de systemd cgroup sürücüsüyle pod seviyesindeki CPU değeri yanlış raporlanıyor ve scheduler her pod'u `Insufficient cpu` ile bekletiyor. `InPlacePodLevelResourcesVerticalScaling=false` feature gate'i bunu çözüyor (ayrıntı script'in içinde).
- Kullanıcı için `~/.kube/config` (izin 600) oluşturur ve Helm'i checksum doğrulamasıyla kurar.

### 4.3 Image'lar, izleme ve uygulama

```bash
infra/scripts/build-images.sh        # 3 image'ı build eder, k3s containerd'sine aktarır (tag: local)
infra/monitoring/install.sh          # (önerilir) Prometheus, Alertmanager, Grafana: ~3-5 dk
infra/scripts/deploy.sh              # namespace + secret'lar + helm upgrade --install + helm test
```

İzleme yığınını uygulamadan **önce** kurmak önerilir: chart, ServiceMonitor ve PrometheusRule'u yalnızca Prometheus Operator CRD'leri cluster'da varsa oluşturuyor. Sonradan kurarsan `infra/scripts/deploy.sh`'i bir kez daha çalıştırman yeterli.

`deploy.sh` şunları yapar:
1. `mern` namespace'ini oluşturur ve Pod Security Admission `restricted` seviyesini zorunlu kılar.
2. [`create-secrets.sh`](infra/scripts/create-secrets.sh) ile her Mongo kullanıcısı için rastgele parolalı Secret'ları oluşturur (var olanlara dokunmaz).
3. `helm upgrade --install --atomic --wait --timeout 5m` çalıştırır. Başarısız olursa önceki revizyona otomatik döner.
4. `helm test` ile frontend → backend → MongoDB yolunu uçtan uca test eder.

Beklenen sonuç: 2 frontend, 2 backend ve 1 mongo pod'u `Running`, `helm test` `Succeeded`.

### 4.4 Tarayıcıdan erişim

Windows'ta **yönetici** PowerShell'de:

```powershell
.\infra\setup\update-hosts.ps1
```

Bu script hosts dosyasına `mern.local → <WSL IP>` satırını yazar. WSL'in IP'si `wsl --shutdown` ya da yeniden başlatma sonrası değişebilir; o zaman script'i tekrar çalıştır. Ardından: **http://mern.local**

Hosts dosyasını değiştirmeden denemek için (WSL içinden):

```bash
curl -H 'Host: mern.local' http://127.0.0.1/api/healthcheck
# {"message":"OK","db":"up",...}
```

### 4.5 Normal bir Ubuntu VM'de

§4.1'i atla; §4.2 ve §4.3 aynen geçerli. `update-hosts.ps1` yerine istemci makinenin hosts dosyasına `<VM IP> mern.local` ekle ya da `ingress.host` değerini gerçek bir DNS adıyla değiştir (`--set ingress.host=...`).

## 5. Docker Compose ile yerel çalıştırma

Kubernetes olmadan aynı image'ları hızlıca doğrulamak için:

```bash
cp .env.example .env
# .env içindeki boş parolaları doldur, örn. her biri için: openssl rand -hex 24
docker compose up -d --build                 # mongo + backend + frontend
docker compose ps                            # hepsi "healthy" olmalı
# http://127.0.0.1:8080
docker compose --profile etl run --rm etl    # bir kez ETL çalıştır
docker compose down                          # durdur (-v: veritabanı volume'unu da sil)
```

Compose ağları Kubernetes'teki NetworkPolicy'leri taklit ediyor: `data` ağı `internal` (dışa çıkış yok), sadece frontend yalnızca `127.0.0.1:8080`'de yayınlanıyor. Container'lar salt okunur dosya sistemi, `cap_drop: ALL` ve `no-new-privileges` ile çalışıyor.

## 6. Test

| Bileşen | Komut | Ne test ediliyor |
| --- | --- | --- |
| backend | `cd mern-project/server && npm ci && npm test` | Doğrulama, HTTP durum kodları, DB yokken 503/readiness, geçersiz id ile çökmeme (birim + HTTP) |
| backend + Mongo | `TEST_MONGODB_URI=mongodb://... npm test` | Gerçek MongoDB'ye karşı CRUD entegrasyon testi (16 test) |
| frontend | `cd mern-project/client && npm ci && npm run lint && npm run test:ci && npm run build` | ESLint (0 uyarı), Jest/RTL, production build |
| ETL | `cd python-project && pip install -r requirements-dev.txt && ruff check . && pytest -q` | Dönüşüm, upsert, duplicate oluşmaması (mongomock); `TEST_MONGODB_URI` ile gerçek Mongo entegrasyon testi |
| e2e (Cypress) | `cd mern-project/client && npx cypress install && CYPRESS_BASE_URL=http://mern.local npx cypress run` | Create → list → edit → delete akışı, doğrulama hatası. Cypress binary'si (~500 MB) ayrıca indirildiği için CI'da ve bu ortamda çalıştırılmadı; uçtan uca kontrolü `helm test` ve elle API testi yapıyor. |
| Deploy edilmiş sistem | `helm test mern -n mern --logs` | frontend → backend → MongoDB (`"db":"up"`) |
| Chart | `helm lint infra/helm/mern-stack --strict` | Şablonlar ve değerler |

Hepsi (Cypress hariç) CI'da da çalışıyor; bkz. [`docs/ci-cd.md`](docs/ci-cd.md#yerelde-aynı-kontroller).

Elle API testi:

```bash
H='Host: mern.local'; U=http://127.0.0.1/api/record
curl -s -H "$H" -H 'Content-Type: application/json' -d '{"name":"Ada","position":"SRE","level":"Senior"}' $U   # 201
curl -s -H "$H" $U                                                                                         # liste
curl -s -o /dev/null -w '%{http_code}\n' -H "$H" $U/abc                                                    # 400 (eskiden süreci çökertiyordu)
```

## 7. Deployment

### 7.1 Elle (yerel image'larla)

```bash
infra/scripts/build-images.sh            # yeni kodla image'ları yeniden build et
infra/scripts/deploy.sh                  # values-local.yaml ile
kubectl -n mern rollout restart deploy/mern-backend deploy/mern-frontend   # aynı "local" tag'i için
```

Yerel akışta tag hep `local` olduğu için Helm değişiklik görmeyebilir; bu yüzden aynı tag'le yeni image'ı devreye almak için `rollout restart` gerekiyor. CI akışında her commit kendi `sha-<7>` tag'ini kullanıyor, böyle bir sorun yok.

### 7.2 CI/CD ile (GitHub Actions)

[`.github/workflows/ci-cd.yml`](.github/workflows/ci-cd.yml):

1. **Kontroller (paralel):** backend, frontend, ETL testleri ve lint; Helm lint, alarm kuralı kontrolü, shellcheck, Trivy config ve secret taraması.
2. **Image'lar:** Üç image build edilir ve Trivy ile taranır. Düzeltmesi olan HIGH/CRITICAL bir açık varsa durur. `main`'de GHCR'a push edilir.
3. **Deploy (`main`, opsiyonel):** Self-hosted runner üzerinde `deploy.sh` ile `ghcr.io/<owner>/*:sha-<7>` image'larını kurar ve `helm test` çalıştırır.

Herhangi bir adım başarısız olursa sonraki aşamalar başlamaz. GitHub tarafında yapılması gerekenler (paket görünürlüğü, runner, environment, `DEPLOY_ENABLED`): [`docs/ci-cd.md`](docs/ci-cd.md#kurulum-github-tarafı).

### 7.3 Ortam değerleri

| Dosya | Kullanım |
| --- | --- |
| [`values.yaml`](infra/helm/mern-stack/values.yaml) | Varsayılanlar (registry'den image, kaynaklar, zamanlamalar, NetworkPolicy) |
| [`values-local.yaml`](infra/helm/mern-stack/values-local.yaml) | Yerel k3s: `global.imageTag=local` |

Başka bir ortam için yeni bir values dosyası ya da `--set` yeterli, örn. `--set ingress.host=app.example.com --set ingress.tls.enabled=true --set ingress.tls.secretName=app-tls`.

## 8. Rollback

**Otomatik:** `deploy.sh` `--atomic` kullanıyor. Pod'lar hazır olmazsa (readiness, `/readyz` → DB ping) ya da `--wait` süresi dolarsa Helm önceki revizyona kendisi döner. CI'da `helm test` başarısız olursa job kırmızı biter.

**Elle:**

```bash
helm -n mern history mern                    # revizyonlar ve hangi image tag'iyle kurulduğu
helm -n mern rollback mern <REVİZYON> --wait # önceki çalışan revizyona dön
helm test mern -n mern --logs                # doğrula
kubectl -n mern get deploy -o wide           # image tag'lerinin geri döndüğünü kontrol et
```

Rollback sonrası doğrulama: `helm test` geçmeli, `kubectl -n mern rollout status deploy/mern-backend` tamamlanmalı, `/api/healthcheck`'teki `version` alanı beklenen sürümü göstermeli ve Alertmanager'da açık `Mern*` alarmı kalmamalı.

**Veritabanı:** Uygulama şeması geriye uyumlu; rollback veriyi değiştirmez. Hatalı bir sürüm veriyi bozduysa [§10](#10-backup-ve-restore)'daki restore kullanılır.

## 9. ETL

- **Ne yapar:** `GITHUB_OWNERS` (varsayılan `kubernetes`) içindeki kullanıcı/organizasyonların repolarını GitHub API'den sayfalı olarak çeker ve `github_etl.repositories` collection'ına yazar.
- **Benzersiz anahtar:** GitHub'ın değişmez repo kimliği `repo_id`. Üzerinde unique index (`uniq_repo_id`) var ve yazım `UpdateOne({repo_id}, ..., upsert=True)` ile yapılıyor. Repo adı değişse ya da başka bir hesaba taşınsa bile aynı kayıt güncellenir.
- **Zamanlama:** `mern-etl` CronJob'u her saat :00'da (UTC), `concurrencyPolicy: Forbid` ile.
- **Log:** Her çalışmanın sonunda tek satırlık JSON özet:

```bash
kubectl -n mern get cronjob mern-etl
kubectl -n mern create job etl-manual-$(date +%s) --from=cronjob/mern-etl   # şimdi çalıştır
kubectl -n mern logs job/<job-adı> | grep 'etl run finished' | jq .
# {"status":"success","fetched":81,"inserted":0,"updated":22,"unchanged":59,
#  "documents_in_collection":81,"distinct_repo_ids":81,"duplicates":0,...}
```

- **GitHub token (opsiyonel):** Token olmadan saatte 60 istek hakkı var, bu ayar için yeterli. Artırmak için: `GITHUB_TOKEN=<token> infra/scripts/create-secrets.sh` (token repoya yazılmaz, Secret olarak tutulur).

## 10. Backup ve restore

```bash
infra/scripts/mongo-backup.sh backup                         # şimdi yedek al (CronJob'dan Job)
infra/scripts/mongo-backup.sh list                           # PVC'deki yedekler
infra/scripts/mongo-backup.sh restore latest --stop-app      # en son yedekten geri yükle
infra/scripts/backup-restore-demo.sh                         # 6 adımlı uçtan uca kanıt senaryosu
```

Saatlik (`:30`) `mongodump` yedeği, doğrulama (`gzip -t`, `mongorestore --dryRun`, sha256), 7 günlük retention, RPO ≤ 1 saat, RTO ≤ 15 dk (ölçülen restore: 7 sn). Runbook: [`docs/backup-restore.md`](docs/backup-restore.md).

## 11. Logging, monitoring ve alarmlar

- **Loglar:** Bütün bileşenler stdout'a satır başına bir JSON yazıyor. nginx'in ürettiği `X-Request-ID`, backend loglarına da geçiyor.
  ```bash
  kubectl -n mern logs -l app.kubernetes.io/name=backend --tail=50
  kubectl -n mern logs -l app.kubernetes.io/name=frontend --tail=50
  ```
- **Metrikler:** Backend'in `/metrics` endpoint'i (istek sayısı, gecikme, `backend_mongodb_up`), kube-state-metrics.
- **Alarmlar:** 8 uygulama alarmı. Örneğin `MernBackendDown`, `MernDatabaseUnreachable`, `MernBackupFailed`, `MernEtlJobFailed`. Üç senaryo gerçekten tetiklenip ölçüldü: [`infra/monitoring/alert-demo.sh`](infra/monitoring/alert-demo.sh).
- **Grafana:**
  ```bash
  kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
  kubectl -n monitoring port-forward svc/kps-grafana 3000:80     # http://localhost:3000, kullanıcı admin, "MERN stack" dashboard'u
  ```

Ayrıntılar: [`docs/monitoring.md`](docs/monitoring.md).

## 12. Güvenlik ve secret yönetimi

- **Secret'lar repoda ya da image'da yok.** Kubernetes'te `create-secrets.sh` rastgele parolalarla oluşturuyor; Compose'da git'e girmeyen `.env` dosyası kullanılıyor. Chart, Secret'lara sadece adlarıyla referans veriyor.
- **Bileşen başına Mongo kullanıcısı:** `app` (sadece `mern_app`'te readWrite), `etl` (sadece `github_etl`'de readWrite), `backup` (backup rolü), `restore` (restore rolü). Hiçbir uygulama bileşeni `root` ile bağlanmıyor; `root` sadece MongoDB pod'unun içinden yapılan yönetim işlerinde (kullanıcı oluşturma, parola rotasyonu, demo'daki collection silme) kullanılıyor.
- **Pod güvenliği:** Namespace'te PSA `restricted`; non-root, salt okunur dosya sistemi, `drop: [ALL]`, seccomp `RuntimeDefault`, ServiceAccount token'ı bağlanmıyor.
- **Ağ:** default-deny NetworkPolicy; sadece gereken akışlar açık (bkz. [mimari §4](docs/architecture.md#4-ağ-politikaları)).
- **Supply chain:** Trivy ile image, config ve secret taraması CI'da kapı olarak çalışıyor; action'lar SHA ile sabitli; Dependabot açık. Şu an üç image'da da her seviyede 0 açık var.

### Secret rotasyonu

Pod'lar Secret'ları ortam değişkeni olarak okuyor, yani yeni bir değer **sadece pod yeniden başladığında** devreye giriyor. MongoDB kullanıcıları ilk açılışta init script'iyle oluşturulduğu için parolanın veritabanında da değiştirilmesi gerekiyor. [`rotate-mongo-password.sh`](infra/scripts/rotate-mongo-password.sh) bunu sırasıyla yapıyor:

```bash
infra/scripts/rotate-mongo-password.sh app      # ya da etl | backup | restore
```

1. Yeni rastgele parolayı MongoDB'de değiştirir (root ile). Bu adım başarısız olursa Secret'a dokunmaz.
2. Secret'ı günceller (parola komut satırında hiç görünmez; stdin ve file descriptor ile aktarılır).
3. `app` için backend'i rolling restart eder. 2 replika ve PDB olduğu için API kesintisiz kalır: test sırasında 60 saniyede 60/60 istek `200` döndü. `etl`, `backup`, `restore` için yeniden başlatma gerekmez, bir sonraki Job yeni Secret'ı okur.

**Root parolası** için: `db.changeUserPassword("root", ...)` ile değiştir, `mern-mongo-root` Secret'ını güncelle ve `kubectl -n mern rollout restart statefulset/mern-mongo` çalıştır (tek replika olduğu için birkaç saniyelik kesinti olur).

Production'da bunun yerine External Secrets Operator + Vault/AWS Secrets Manager ve Reloader (Secret değişince otomatik rolling restart) önerilir; Vault'un database secrets engine'i ile kısa ömürlü, otomatik dönen kullanıcılar da mümkün.

## 13. Temizlik

```bash
# Uygulama (PVC'ler kalır: Mongo verisi Retain, yedek PVC'si helm "keep")
helm -n mern uninstall mern

# Uygulamayı verisi ve yedekleriyle birlikte tamamen sil (GERİ ALINAMAZ)
kubectl delete namespace mern

# İzleme yığını ve CRD'leri
helm -n monitoring uninstall kps
kubectl delete namespace monitoring
kubectl get crd -o name | grep monitoring.coreos.com | xargs -r kubectl delete

# Docker Compose ve image'lar
docker compose down -v
docker image rm mern-backend:local mern-frontend:local github-etl:local

# k3s'in kendisi (tüm cluster)
sudo /usr/local/bin/k3s-uninstall.sh
```

Windows'ta hosts dosyasındaki `# managed by update-hosts.ps1` ile biten satırı sil. WSL dağıtımını tamamen kaldırmak için: `wsl --unregister Ubuntu-24.04` (dağıtımdaki her şey silinir).

## 14. Troubleshooting

| Belirti | Sebep | Çözüm |
| --- | --- | --- |
| Pod'lar `Pending`, event'te `Insufficient cpu` | k8s 1.37 + systemd cgroup: pod CPU'su yanlış raporlanıyor (WSL) | `/etc/rancher/k3s/config.yaml`'da feature gate var mı kontrol et; `sudo ./infra/setup/setup-node.sh $USER` tekrar çalıştır |
| k3s açılmıyor, logda `cgroup v1` | WSL cgroup v1 ile açılmış | `.wslconfig`'deki `kernelCommandLine` satırı, sonra `wsl --shutdown` |
| Bir süre sonra cluster'a ulaşılamıyor, CronJob'lar çalışmamış | WSL dağıtımı boşta kapandı | §4.1'deki keepalive'ı çalıştır |
| Tarayıcıda `mern.local` açılmıyor | WSL IP'si değişti | Yönetici PowerShell'de `.\infra\setup\update-hosts.ps1` |
| `ErrImageNeverPull` / `ImagePullBackOff` (yerel) | Image k3s'e aktarılmamış | `infra/scripts/build-images.sh` (k3s containerd'sine import eder) |
| Yeni kod yerelde devreye girmedi | Tag hep `local`, Helm fark görmedi | `kubectl -n mern rollout restart deploy/mern-backend deploy/mern-frontend` |
| API `503`, `/api/healthcheck` → `"db":"down"` | Backend MongoDB'ye ulaşamıyor | `kubectl -n mern get pod mern-mongo-0`, `kubectl -n mern logs mern-mongo-0`; Secret ve NetworkPolicy etiketlerini kontrol et. Backend kendi kendine yeniden bağlanır, restart gerekmez |
| `helm upgrade` takıldı ya da geri alındı | Pod'lar hazır olmadı | `kubectl -n mern get events --sort-by=.lastTimestamp \| tail -20`, `kubectl -n mern describe pod <pod>` |
| `helm test` `Connection refused` | Test pod'unun çıkış izni yok | `mern-frontend-clients` NetworkPolicy'si kurulu mu: `kubectl -n mern get netpol` |
| ETL Job'u `Failed`, log'da `403` / `rate limit` | GitHub anonim limiti (60/saat) doldu | Bir sonraki saati bekle ya da `GITHUB_TOKEN=... infra/scripts/create-secrets.sh` |
| ETL Job'u `Failed`, `Authentication failed` | Mongo parolası Secret ile uyuşmuyor | Secret'ı elle değiştirme; `infra/scripts/rotate-mongo-password.sh etl` kullan |
| PSA hatası: `violates PodSecurity "restricted"` | Kendi eklediğin pod güvenlik ayarları eksik | Chart'taki `mern.podSecurityContext` / `mern.containerSecurityContext` şablonlarını kullan |
| Grafana CrashLoop (ilk kurulum) | İlk açılış migration'ları yavaş | `kubectl -n monitoring get pods -w` ile bekle; values'taki `initialDelaySeconds: 240` bunun için |
| `AlertmanagerClusterCrashlooping` alarmı (WSL) | WSL saat kayması, gerçek restart yok | Bu ortamda kapalı; bkz. [`docs/monitoring.md`](docs/monitoring.md#wsle-özgü-yanlış-alarm) |

Genel teşhis sırası:

```bash
kubectl -n mern get pods,svc,ingress,cronjob,pvc
kubectl -n mern get events --sort-by=.lastTimestamp | tail -20
kubectl -n mern logs deploy/mern-backend --tail=50
helm -n mern history mern
helm test mern -n mern --logs
```

## 15. Bilinen sınırlamalar

- **Tek node, tek MongoDB.** Node ya da disk kaybında veri ve yedek birlikte kaybolur. Production için: yönetilen Kubernetes, 3 üyeli replica set (ya da MongoDB Atlas) ve cluster dışındaki object storage'a yedek. Bkz. [`docs/backup-restore.md`](docs/backup-restore.md#7-bilinen-sınırlamalar--known-limitations).
- **Kimlik doğrulama yok.** Uygulamada auth yok (F-23); production'da ingress önüne OIDC (oauth2-proxy) konmalı.
- **TLS yerelde kapalı.** Chart TLS'i destekliyor (`ingress.tls`); yerel ortamda sertifika yok.
- **Bildirim kanalı yok.** Alarmlar Alertmanager'a ulaşıyor ama Slack/e-posta entegrasyonu credential gerektirdiği için bağlanmadı.
- **Merkezi log ve kalıcı metrik yok.** Loglar `kubectl logs` ile, metrikler 3 gün emptyDir'de.
- **CRA bakımı durdu.** Build zincirindeki açıklar production image'ına girmiyor; Vite'a geçiş kapsam dışı (F-20).
- **WSL'e özgü ayarlar.** Keepalive, feature gate ve `AlertmanagerClusterCrashlooping`'in kapatılması yalnızca bu ortam için; normal bir VM'de ilk ikisi zararsız, üçüncüsü geri açılabilir.

Tam liste ve gerekçeler: [`docs/findings.md`](docs/findings.md#bilinçli-olarak-kapsam-dışı-bırakılanlar).
