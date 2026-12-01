# CASE SONU CEVAPLARI

Bu dosyada aşağıdaki soruların tamamını, yaptığınız çalışma ile doğrudan ilişkilendirerek cevaplayın.

Cevaplarınızın kısa, somut ve teknik kararlarınızı açıklayacak düzeyde olması beklenmektedir. Gerekli gördüğünüz yerlerde ilgili kaynak koduna, manifest dosyasına, pipeline adımına veya dokümana dosya yolu vererek referans verebilirsiniz. Çalışma kanıtları ve ekran görüntüleri ayrıca `TESLIM_KANITLARI.md` dosyasında sunulmalıdır.

---

## Aday Bilgileri

- **Ad Soyad:** Recep Sefa Turgut
- **Repository adresi:** https://github.com/recepturgut/devops-case-2026
- **Çalışmanın tamamlandığı tarih:** 2026-12-01
- **Kullanılan hedef ortam:** Sanal Makine + Yerel Kubernetes: Windows 11 üzerinde WSL2 (Ubuntu 24.04) içinde tek node'lu **k3s v1.37.2**, Helm 3.21. Yerel doğrulama için ek olarak Docker Compose.

---

## 1. Mimari ve İstek Akışı

**Cevap:**

Diyagram ve düzenlenebilir kaynağı (Mermaid): [`docs/architecture.md`](docs/architecture.md).

**Bileşenler** (`mern` namespace'i, Helm chart [`infra/helm/mern-stack`](infra/helm/mern-stack)):
- **frontend:** nginx-unprivileged üzerinde React build'i. 2 replika. `/api/` isteklerini backend'e proxy'liyor.
- **backend:** Express API. 2–4 replika (HPA).
- **mongo:** MongoDB 8.0 StatefulSet, 2Gi PVC.
- **etl:** Saatlik CronJob.
- **backup:** Saatlik CronJob ve askıda bekleyen bir restore şablonu.
- **monitoring:** `monitoring` namespace'inde Prometheus, Alertmanager ve Grafana.

**Bir isteğin yolu** (ör. "Create Record"):
1. Tarayıcı `POST http://mern.local/api/record` gönderiyor. `mern.local`, Windows hosts dosyasında WSL'in IP'sine yönlendirilmiş.
2. İstek k3s'in **Traefik** ingress controller'ına 80 portundan ulaşıyor. Bu, cluster'ın dışarıya açık **tek** noktası. `mern` Ingress'i isteği `mern-frontend` ClusterIP Service'ine gönderiyor.
3. **nginx** isteğe bir `X-Request-ID` atıyor, JSON access log yazıyor ve `/api/` önekini koruyarak isteği `http://mern-backend:5050`'ye (ClusterIP) iletiyor. Tarayıcı backend'i hiç görmüyor; aynı origin olduğu için CORS gerekmiyor (bulgu F-01, F-10).
4. **backend** girdiyi doğruluyor (beyaz liste, tip, uzunluk, 10 kB body limiti). MongoDB'ye yalnızca `mern_app` veritabanında `readWrite` yetkisi olan `app` kullanıcısıyla, `mern-mongo` headless Service'i üzerinden bağlanıyor. Sonuca göre `201`, `400`, `404` ya da `503` dönüyor; her isteği aynı `request_id` ile logluyor ve metrik olarak sayıyor.
5. **MongoDB** `mern-mongo-0` pod'unda çalışıyor; verisi `data-mern-mongo-0` PVC'sinde.

Her adım bir NetworkPolicy ile sınırlı. Namespace'te her şey varsayılan olarak yasak; sadece Traefik → frontend → backend → mongo, ETL → mongo ve GitHub (443), backup → mongo, Prometheus → backend akışları açık.

---

## 2. Kritik Bulgular ve Önceliklendirme

**Cevap:**

Önceliklendirmede üç eksen kullandım: **etki** (kullanıcı, veri, güvenlik), **olasılık** (ne kadar kolay tetiklenir) ve **tespit edilebilirlik**. Sessiz başarısızlıkları bir seviye yukarı aldım. Toplam 24 bulgu [`docs/findings.md`](docs/findings.md)'de.

En kritik üçü:

1. **F-02: Tek bir istekle servisin çökertilmesi (DoS).** `GET /record/abc` → `new ObjectId("abc")` async handler içinde exception fırlatıyordu. Express 4 bunu yakalamadığı için *unhandled rejection* oluşuyor ve Node süreci kapanıyordu. Kimlik doğrulaması olmayan, anonim tek bir istek yetiyor (olasılık çok yüksek, etki tam kesinti). Çözüm: id doğrulaması ile `400`, bütün handler'larda merkezi hata yönetimi. Test: [`server/test/app.test.mjs`](mern-project/server/test/app.test.mjs).
2. **F-01 / F-03: Uygulama hedef ortamda hiç çalışmıyordu.** Frontend API'yi 5 yerde `http://localhost:5050`'ye sabitlemişti; yani tarayıcı kullanıcının kendi makinesine istek atıyordu. Backend ise MongoDB'ye ilk denemede bağlanamazsa modül yüklenirken çöküyordu. Kubernetes'te Mongo'nun birkaç saniye geç açılması olağan, bu da CrashLoopBackOff demek. Çözüm: göreli `/api` yolu ve nginx proxy'si; arka planda exponential backoff ile bağlanma; DB yokken `503`.
3. **F-04: Secret sızıntısı riski.** Kod `config.env` okuyordu ama `.gitignore` sadece `.env*` dosyalarını dışarıda tutuyordu. Atlas bağlantı dizesi (kullanıcı adı ve parola) kolayca commit edilebilirdi. Bir secret git geçmişine girdiğinde geri almanın yolu yok; tek çare rotasyon. Çözüm: konfigürasyon yalnızca ortam değişkenlerinden okunuyor, Kubernetes'te Secret'lar kullanılıyor, CI'da Trivy secret taraması var.

Hemen arkasından gelenler: health check'in DB'yi kontrol etmemesi (F-07), yanlış HTTP durum kodları (F-06, hataları izlemeyi imkânsız kılıyordu) ve ETL'in hiç veri yazmaması (F-13).

---

## 3. Kapsam Dışında Bırakılan Konular

**Cevap:**

| Konu | Gerekçe |
| --- | --- |
| **Uygulamaya kimlik doğrulama** (F-23) | Fonksiyonel bir geliştirme; case kapsamı deployment ve operasyon. Riski azaltmak için backend dışarıya açılmadı ve sadece Ingress üzerinden erişiliyor. Production önerisi: Ingress önünde OIDC (oauth2-proxy) ya da kurumsal SSO. |
| **CRA → Vite geçişi** (F-20) | `react-scripts`'in açıkları yalnızca build zamanında var; production image'ı sadece statik dosyalar ve nginx içeriyor ve Trivy'de 0 açık gösteriyor. Geçiş, build zincirinin baştan yazılması demek. |
| **MongoDB replica set / sharding** | Tek node'lu bir ortamda üç replika aynı diskte durur ve gerçek bir yüksek erişilebilirlik sağlamaz; sadece karmaşıklık ekler. Production önerisi soru 5'te. |
| **Cluster dışında yedek ve şifreleme** | Bu ortamda object storage yok. Elle off-site kopya alma komutu ve production tasarımı runbook'ta ([`docs/backup-restore.md` §7](docs/backup-restore.md#7-bilinen-sınırlamalar--known-limitations)). |
| **Gerçek bildirim kanalı** (Slack, e-posta) | Webhook ya da token gerektiriyor; repoya credential koymamak için bağlanmadı. Alarmlar Alertmanager'a kadar ulaşıyor ve yönlendirmeleri test edildi. |
| **Merkezi log toplama** (Loki) ve **kalıcı metrik deposu** | Kaynak sınırlı tek bir node'da; loglar zaten JSON, eklemek bir parse kuralı gerektirmiyor. |
| **UI'da sayfalama, form UX** | Fonksiyonel; riskli kısım API'de limit ile kapatıldı (varsayılan 100, en fazla 500 kayıt). |
| **Cypress e2e testinin CI'da çalışması** | Cypress binary'si (~500 MB) her çalışmada indirilmesi gereken pahalı bir adım. Deploy sonrası uçtan uca kontrolü `helm test` yapıyor; Cypress testi düzeltilip hazır bırakıldı. |
| **Image imzalama, SBOM, Terraform** | Bu sürede öncelik düşük. Bir sonraki adım cosign ve SBOM attestation ([`docs/ci-cd.md`](docs/ci-cd.md#bilinen-sınırlamalar)). |

---

## 4. Hedef Ortam Seçimi

**Cevap:**

**Neden yerel VM + k3s:**
- **Maliyet ve kimlik bilgisi yok.** Cloud hesabı, kart ya da repoya sızabilecek bir erişim anahtarı gerekmiyor. Değerlendirici repoyu bir Ubuntu VM'de aynı script'lerle yeniden kurabiliyor.
- **Gerçek bir Kubernetes.** k3s tam uyumlu bir Kubernetes; ingress (Traefik), dinamik PVC (local-path), metrics-server (HPA için) ve NetworkPolicy controller'ı hazır geliyor. Yazılan chart, yönetilen bir cluster'da da aynen çalışır.
- **Kurulum kodla.** Node hazırlığı tek bir idempotent script ([`infra/setup/setup-node.sh`](infra/setup/setup-node.sh)); k3s ve Helm sürümleri sabit.

WSL2 seçimi geliştirme makinesinin Windows olmasından kaynaklanıyor ve kendine özgü üç sorun çıkardı: cgroup v2'nin zorunlu kılınması, k8s 1.37 + systemd cgroup sürücüsünde pod CPU'sunun yanlış raporlanması (feature gate ile çözüldü), ve dağıtımın boşta kapanması (keepalive). Hepsi README'de belgelendi.

**Production'da farklı olarak:**

| Alan | Bu çözüm | Production |
| --- | --- | --- |
| Cluster | Tek node k3s | Yönetilen Kubernetes (EKS/AKS/GKE), en az 3 node, birden fazla availability zone |
| Veritabanı | Tek StatefulSet | MongoDB Atlas ya da operator ile 3 üyeli replica set (soru 5) |
| Yedek | Aynı diskte PVC | Versioning ve Object Lock'lu object storage, PITR |
| Dış erişim | Traefik, HTTP, hosts dosyası | Cloud load balancer, cert-manager ile TLS, DNS, WAF |
| Secret | `create-secrets.sh` | External Secrets Operator + Vault / Secrets Manager, Reloader |
| Altyapı | Script | Terraform / OpenTofu (network, cluster, IAM) |
| Deploy | Self-hosted runner, `helm upgrade` | GitOps (Argo CD), staging → production onayı, canary |
| Gözlem | emptyDir Prometheus, `kubectl logs` | Kalıcı metrik (Thanos/Mimir), Loki, Slack/PagerDuty |
| Kimlik | Yok | OIDC ve SSO |

---

## 5. MongoDB Yaklaşımı

**Cevap:**

**Seçim:** Resmi `mongo:8.0.38-noble` image'ı ile tek replikalı bir **StatefulSet**, `volumeClaimTemplates` ile 2Gi PVC ve **headless Service** ([`templates/mongo.yaml`](infra/helm/mern-stack/templates/mongo.yaml)).
- **StatefulSet:** Pod'a sabit bir kimlik (`mern-mongo-0`) ve ona bağlı, pod silinse bile aynı kalan bir disk veriyor. Ayrıca güncellemelerde aynı anda iki Mongo'nun aynı veri dizinini açmasını engelliyor. Bunu test ettim: pod silindi ve yeniden oluştuğunda veri yerindeydi.
- **Veri korunuyor:** `persistentVolumeClaimRetentionPolicy: Retain` sayesinde `helm uninstall` ya da scale-down veriyi silmiyor.
- **Headless Service:** Pod'a sabit bir DNS adı veriyor (`mern-mongo-0.mern-mongo`). Replica set'e geçişte de aynı yapı kullanılır.
- **Güvenlik:** Bileşen başına bir kullanıcı oluşturuluyor (`app`, `etl`, `backup`, `restore`), her birinin sadece ihtiyacı olan rolü var ([`files/init-users.js`](infra/helm/mern-stack/files/init-users.js)). `root`'u hiçbir uygulama kullanmıyor. Pod non-root (uid 999) ve salt okunur dosya sistemiyle çalışıyor; NetworkPolicy gereği sadece etiketli istemciler bağlanabiliyor.
- **Kaynak:** WiredTiger cache'i bellek limitinin altında tutmak için 0.25 GB'a sabitlendi (varsayılan, node RAM'inin yarısını hedefler ve OOMKill'e yol açardı). Readiness probe `mongosh ping` ile, liveness TCP ile yapılıyor.

**Değerlendirilen alternatifler:**

| Alternatif | Artı | Eksi | Karar |
| --- | --- | --- | --- |
| **MongoDB Atlas** (yönetilen) | HA, yedek, PITR, yama hazır; operasyon yükü yok | Cloud hesabı ve internet bağımlılığı, maliyet, credential yönetimi; case'i yeniden üretmek zorlaşır | Production için ilk tercih |
| **Operator** (MongoDB Community Operator / Percona) | Replica set, kullanıcı ve TLS yönetimi, Percona'da PITR yedeği | CRD'ler ve operator'ın kendi yaşam döngüsü; tek node'da HA kazancı yok | Kendi cluster'ında production için tercih |
| **Bitnami Helm chart'ı** | Hazır | Image ve chart lisans/dağıtım değişiklikleri, kontrol azalıyor | Hayır |
| **Deployment + PVC** | Basit | Rolling update sırasında iki pod aynı volume'u açmaya çalışabilir; sabit kimlik yok | Hayır |
| **Tek StatefulSet (seçilen)** | Az parça, tamamen anlaşılır, resmi image | HA yok, PITR yok; node kaybı = kesinti ve veri riski | Bu ortam için |

**Operasyonel trade-off:** Tek replikada Mongo pod'u yeniden başlarken (ör. image güncellemesi) birkaç saniyelik bir yazma kesintisi oluyor. Backend bunu `503 + Retry-After` ile karşılıyor ve kendisi yeniden bağlanıyor (soru 10). RPO saatlik yedekle sınırlı (soru 16).

---

## 6. Helm veya Manifest Yönetimi

**Cevap:**

**Helm kullandım** ([`infra/helm/mern-stack`](infra/helm/mern-stack)). Çözdüğü problemler:

1. **Tek bir değerin pek çok yerde kullanılması.** Release adı, image registry ve tag, Secret adları, DB adları ve etiketler 20'den fazla kaynakta geçiyor. Bunlar `_helpers.tpl`'de bir kez tanımlı (`mern.image`, `mern.secret`, `mern.mongoEnv`, `mern.containerSecurityContext`, ...). Örneğin güvenlik ayarı her pod'a aynı şablondan geliyor; birini unutmak mümkün değil.
2. **Ortam farkları.** `values.yaml` ve `values-local.yaml` var. CI aynı chart'ı `--set global.imageRegistry=ghcr.io/<owner> --set global.imageTag=sha-<7>` ile kuruyor.
3. **Sürüm ve rollback.** Her deploy bir revizyon. `--atomic` ile başarısız bir upgrade kendiliğinden geri alınıyor (test edildi, soru 11). `helm rollback` tek komut.
4. **Deploy sonrası test.** `helm test`, frontend → backend → MongoDB yolunu deploy edilmiş sistemde doğruluyor.
5. **Koşullu kaynaklar.** ServiceMonitor ve PrometheusRule sadece Prometheus Operator CRD'leri varsa oluşturuluyor (`.Capabilities.APIVersions.Has`). Böylece chart izleme yığını olmadan da kurulabiliyor.
6. **Kaynak koruma.** Yedek PVC'sinde `helm.sh/resource-policy: keep` var; `helm uninstall` yedekleri silmiyor.

**Alternatiflerle karşılaştırma:**
- **Düz manifest:** En okunaklı yol, ama her ortam için kopya dosyalar gerekiyor; tag ya da isim değişikliği birçok dosyada elle yapılıyor. Sürüm geçmişi ve otomatik rollback yok.
- **Kustomize:** Şablon dili olmadan overlay ile ortam farkı veriyor ve `kubectl`'e gömülü. Ama koşullu kaynak (CRD varsa ServiceMonitor), döngüler (backup ve restore aynı CronJob şablonundan `range` ile üretiliyor) ve hook'lar (`helm test`) zor. Revizyon geçmişi ve `--atomic` yok.

**Getirdiği ek karmaşıklık:** Go template sözdizimi hataya açık; boşluk ve girinti hataları render'dan sonra ortaya çıkıyor. Bunu bizzat yaşadım: `severity:critical` (boşluksuz) yazımı YAML'da etiketin sessizce kaybolmasına yol açtı ve `helm lint` bunu yakalamadı. Önlem olarak CI'da `helm lint --strict`, render edilmiş çıktı üzerinde `promtool` ve her alarmda `severity`/`namespace` etiketlerini zorunlu tutan bir kontrol var. Ayrıca release durumu cluster'da Secret olarak tutuluyor; elle yapılan `kubectl` değişiklikleri bir sonraki upgrade'de ezilebiliyor.

---

## 7. Kubernetes Service Tipleri

**Cevap:**

**Kriter:** "Bu servise cluster dışından kimin erişmesi gerekiyor?" Cevap "hiç kimse" ise `ClusterIP`. Dış erişim gereken tek şey kullanıcı arayüzü, ve o da L7 kuralları (host, path, TLS) gerektirdiği için Service tipiyle değil **Ingress** ile açılıyor.

| Service | Tip | Gerekçe |
| --- | --- | --- |
| `mern-frontend` | `ClusterIP` (80 → 8080) | Dışarıya Ingress (`mern.local`) üzerinden açılıyor. NodePort yok; böylece node IP'si ve rastgele port ile erişilemiyor. |
| `mern-backend` | `ClusterIP` (5050) | Sadece frontend'in nginx'i ve Prometheus erişiyor. Dışarıya açılsaydı `/metrics` ve probe uçları da açılırdı. |
| `mern-mongo` | **headless** (`clusterIP: None`) | StatefulSet pod'una sabit DNS adı (`mern-mongo-0.mern-mongo`); yük dengeleme istenmiyor, istemci doğrudan pod'a bağlanıyor. Replica set'e geçişte zorunlu. |
| Prometheus, Alertmanager, Grafana | `ClusterIP` | Yönetim arayüzleri; `kubectl port-forward` ile erişiliyor. |
| Traefik (k3s) | `LoadBalancer` (k3s ServiceLB) | Cluster'ın tek dış giriş noktası; node'un 80/443 portlarını kullanıyor. |

**NodePort** kullanmadım: Her node'da 30000+ portu açar, TLS ve host kuralı yoktur. **ExternalName**'e gerek olmadı; yönetilen bir veritabanına (Atlas) geçilirse backend'in aynı DNS adıyla dış servise yönlendirilmesi için kullanılabilir.

**Gereksiz dış erişimi engelleyen katmanlar:**
1. Sadece Traefik dışarıda; diğer her şey ClusterIP.
2. nginx sadece `/api/` yolunu proxy'liyor; backend'in `/metrics`, `/healthz`, `/readyz` uçları dışarıdan erişilemiyor.
3. Default-deny NetworkPolicy: Pod IP'sini bilen başka bir namespace'teki pod bile backend'e ya da Mongo'ya bağlanamıyor (test edildi).
4. Compose'da sadece frontend, sadece `127.0.0.1:8080`'de yayınlanıyor.

---

## 8. Kubernetes Workload Türleri

**Cevap:**

| Bileşen | Workload | Stateless/stateful | Kalıcı depolama | Kimlik/sıra | Sıklık | Restart davranışı | Ölçekleme |
| --- | --- | --- | --- | --- | --- | --- | --- |
| frontend | **Deployment** | Stateless (statik dosya + proxy) | Yok (salt okunur fs, `/tmp` emptyDir) | Gerekmez | Sürekli | `Always`; liveness `/healthz` | 2 replika, PDB `minAvailable: 1` |
| backend | **Deployment + HPA** | Stateless (durum Mongo'da) | Yok | Gerekmez | Sürekli | `Always`; liveness DB'den bağımsız (DB kesintisinde restart döngüsü olmasın diye) | HPA 2–4, CPU %70; PDB 1; `maxUnavailable: 0` |
| mongo | **StatefulSet** | Stateful | PVC (`volumeClaimTemplates`), Retain | Sabit ad `mern-mongo-0`, sıralı başlatma, tek yazıcı garantisi | Sürekli | `Always`; startup probe ile ilk açılışa süre tanınıyor | 1 (yatay ölçekleme replica set gerektirir) |
| etl | **CronJob** | Her çalışma bağımsız | Yok | Gerekmez | Saatte bir (`0 * * * *`, UTC) | `restartPolicy: Never`, `backoffLimit: 2`, `activeDeadlineSeconds: 900`; `concurrencyPolicy: Forbid` (bir önceki çalışma bitmeden yenisi başlamaz) | Gerekmez |
| backup | **CronJob** | Her çalışma bağımsız | Ayrı yedek PVC'si | Gerekmez | Saatte bir (`30 * * * *`) | `backoffLimit: 1`, `Forbid` | Gerekmez |
| restore | **Askıda CronJob** (`suspend: true`) | — | Yedek PVC'si salt okunur | — | Sadece elle (`create job --from`) | `backoffLimit: 0`: yarım bir restore'u otomatik tekrarlamak istenmiyor | — |

Karar kuralları:
- **Sürekli çalışan ve durumsuz → Deployment.** Pod'lar birbirinin yerine geçebiliyor; rolling update, HPA ve PDB doğal olarak çalışıyor.
- **Kalıcı disk + sabit kimlik + tek yazıcı → StatefulSet.**
- **Bitip çıkış koduyla sonuç veren iş → Job.** Zamanlanmışsa CronJob. ETL'i Deployment içinde bir `sleep 3600` döngüsü olarak çalıştırmak, başarısızlığın Kubernetes'te görünmemesine yol açardı. CronJob'da her çalışmanın kendi Job'u, logu ve başarılı/başarısız durumu var; alarmlar da bu durumu kullanıyor (`kube_job_status_failed`).
- **Restore neden askıda bir CronJob:** Restore şablonu (güvenlik ayarları, NetworkPolicy etiketleri, PVC bağlantısı) chart'ta tek yerde dursun ve script sadece hangi dosyanın geri yükleneceğini versin diye.

---

## 9. Konfigürasyon ve Secret Yönetimi

**Cevap:**

**Konfigürasyon:** 12-factor yaklaşımı, her şey ortam değişkeni.
- Backend: [`server/config.mjs`](mern-project/server/config.mjs) (`PORT`, `MONGODB_URI`, `MONGODB_DB`, `MONGODB_MAX_POOL_SIZE`, `MONGODB_TIMEOUT_MS`, `LOG_LEVEL`, `CORS_ORIGIN`, ...). Production'da `MONGODB_URI` zorunlu, yoksa uygulama açılmıyor.
- ETL: `GITHUB_OWNERS`, `GITHUB_MAX_PAGES`, `MONGODB_*`.
- frontend: nginx'in backend adresi (`BACKEND_URL`) container açılırken `envsubst` ile şablona yazılıyor. Aynı image her ortamda çalışıyor.
- Değerler Helm `values.yaml`'dan geliyor; image'larda ortam bilgisi yok.

**Secret'lar:**
- Repoda ya da image'da secret yok. `.gitignore`, `.dockerignore` ve CI'daki Trivy secret taraması bunu garanti altına alıyor.
- Kubernetes'te [`create-secrets.sh`](infra/scripts/create-secrets.sh) her Mongo kullanıcısı için rastgele parolayla bir Secret oluşturuyor. Parola komut satırında görünmüyor (file descriptor ile aktarılıyor). Var olan Secret'ların üzerine yazılmıyor.
- Chart Secret'lara sadece adlarıyla referans veriyor (`secretKeyRef`). Bağlantı dizesi pod içinde, Kubernetes'in bağımlı ortam değişkeni özelliğiyle (`$(MONGO_PASSWORD)`) oluşturuluyor; yani parola manifestlerde ve Helm release kaydında hiç görünmüyor.
- Her bileşenin kendi kullanıcısı ve Secret'ı var; birinin sızması diğer veritabanlarını açmıyor.
- ServiceAccount token'ı pod'lara bağlanmıyor (`automountServiceAccountToken: false`); bir pod ele geçirilse bile Kubernetes API'sine erişip Secret okuyamıyor.
- Docker Compose'da git'e girmeyen bir `.env` dosyası kullanılıyor; şablonu `.env.example`.

**Secret değişince ya da rotate edilince:** Ortam değişkenleri yalnızca container başlarken okunduğu için yeni değerin devreye girmesi kontrollü bir **rolling restart** gerektiriyor. MongoDB parolaları ilk açılışta oluşturulduğu için parolanın veritabanında da değişmesi gerekiyor. Bunu [`infra/scripts/rotate-mongo-password.sh`](infra/scripts/rotate-mongo-password.sh) sırasıyla yapıyor:
1. Parolayı önce MongoDB'de değiştiriyor. Bu adım başarısız olursa Secret'a dokunmuyor.
2. Secret'ı güncelliyor.
3. `app` için backend'i rolling restart ediyor. `maxUnavailable: 0` ve PDB ile her an en az bir pod hazır kalıyor. Eski pod'ların açık bağlantıları zaten doğrulanmış olduğundan çalışmaya devam ediyor.

**Ölçülen:** `app` parolası rotasyonu sırasında 60 saniyede 60/60 istek `200` döndü (kesintisiz). `etl` ve `backup` rotasyonundan sonra ETL ve yedek Job'ları yeni parolayla başarıyla çalıştı.

**Production'da:** External Secrets Operator ile Vault / AWS Secrets Manager'dan senkronizasyon ve Stakater Reloader (Secret değişince otomatik rolling restart). Daha da iyisi, Vault'un database secrets engine'iyle her pod için kısa ömürlü, otomatik dönen kullanıcılar; bu durumda elle rotasyon hiç gerekmez. Secret'ların etcd'de şifrelenmesi (KMS provider) de gerekir.

---

## 10. MongoDB Erişim Problemi

**Cevap:**

Davranış tasarlandı ve gerçek bir kesintiyle test edildi: `kubectl scale statefulset mern-mongo --replicas=0`, 2026-11-26.

| Katman | Davranış | Neden |
| --- | --- | --- |
| **backend süreci** | Çalışmaya devam ediyor. Sürücü 3 sn'lik `serverSelectionTimeoutMS` ile hızlı hata veriyor; bağlantı arka planda exponential backoff ile yeniden deneniyor ([`db/conn.mjs`](mern-project/server/db/conn.mjs)). | Eski kod açılışta çöküyordu (F-03); istekler 30 sn asılı kalıyordu. |
| **liveness** (`/healthz`) | **DB'ye bağlı değil**, `200` dönmeye devam ediyor. Testte backend pod'larının hiçbiri yeniden başlamadı. | DB kesintisinde backend'i yeniden başlatmak hiçbir şeyi düzeltmez; sadece restart döngüsü ve gereksiz yük üretir. |
| **readiness** (`/readyz`) | DB ping'i başarısız → `503`. Pod ~10 sn içinde Service endpoint'lerinden çıkıyor. | Bir pod DB'ye ulaşamıyorsa ona trafik gönderilmemeli. Sadece bir pod'un ağ sorunu varsa diğerleri hizmete devam eder. Ayrıca yanlış DB ayarıyla yapılan bir deploy hiç hazır olmuyor ve `--atomic` onu geri alıyor. |
| **kullanıcı istekleri** | Her yanıt `503` + `Retry-After: 5`, JSON gövdeyle. İlk saniyelerde bunu backend dönüyor; bütün pod'lar hazır olmaktan çıkınca nginx dönüyor. UI "API unavailable: service temporarily unavailable…" gösteriyor; create formu verileri kaybetmeden formda kalıyor. | |
| **alarm** | `MernDatabaseUnreachable` (critical) testte ~95 sn içinde Alertmanager'a ulaştı. | |
| **toparlanma** | Mongo açılınca API **15–16 sn** içinde kendiliğinden `200`'e döndü (Mongo'nun açılışı, readiness ve backend'in yeniden bağlanması dahil); alarm 47 sn'de kapandı. Restart gerekmedi. | |

**Testte bulunan ve düzeltilen sorun:** İlk denemede, bütün backend pod'ları readiness'tan düşünce nginx kullanıcıya HTML `502 Bad Gateway` sayfası gösterdi. Ne `Retry-After` vardı ne de UI'ın okuyabileceği bir mesaj. nginx'e `error_page 502 504` ile JSON `503` yanıtı eklendi ([`default.conf.template`](mern-project/client/nginx/default.conf.template)). Tekrar testinde kesinti boyunca yanıtların hepsi JSON 503 oldu.

**Production'da ek önlemler:**
- **Replica set** (3 üye): Primary düştüğünde ~10 sn içinde yeni primary seçilir; sürücü `retryWrites` ile işlemi tekrarlar. Kesinti dakikalardan saniyelere iner.
- **Okumalarda kademeli bozulma:** Liste için kısa süreli cache ya da `readPreference: secondaryPreferred`, yazmalar için kuyruk (yazma işlemlerinin kaybolmaması gerekiyorsa).
- İstemci tarafında `Retry-After`'a uyan, jitter'lı tekrar deneme; sunucuda circuit breaker (DB'ye sürekli istek yağdırmamak için).
- Bağlantı havuzu sınırları (`maxPoolSize`) ve zaman aşımlarının yük testiyle ayarlanması.

---

## 11. Hatalı Deployment ve Rollback

**Cevap:**

**Tespit:** Hatanın türüne göre katmanlı:

| Katman | Neyi yakalıyor |
| --- | --- |
| CI | Derleme, lint, birim ve entegrasyon testleri, Trivy; başarısız olursa image hiç üretilmiyor. |
| Rollout | `maxUnavailable: 0`: Yeni pod hazır (readiness → DB ping) olmadan eski pod kapanmıyor. Bozuk bir sürüm hiç trafik almıyor. |
| `helm upgrade --atomic --wait` | Süre içinde hazır olmayan bir rollout'u **kendiliğinden geri alıyor**. |
| `helm test` | Deploy edilmiş sistemde frontend → backend → MongoDB yolunu doğruluyor (`"db":"up"`). |
| Çalışma zamanı | `MernBackendHighErrorRate` (5xx > %5, 5 dk), `MernBackendDown`, `MernPodCrashLooping`; Grafana'da sürüme göre hata oranı ve p95 gecikme; `/api/healthcheck`'teki `version` alanı. |

**Test edildi (2026-11-26):** Backend var olmayan bir image ile deploy edildi (`--set backend.image.repository=mern-backend-does-not-exist`):
- Yeni pod `ErrImagePull` ile hiç hazır olmadı. Eski iki pod hizmete devam etti; bu sırada API'ye yapılan **93 isteğin 93'ü `200`** döndü.
- `--atomic` 90 sn'lik sürenin sonunda release'i kendiliğinden geri aldı: revizyon 18 `failed`, revizyon 19 "Rollback to 17".
- Deployment'ın image'ı yeniden `mern-backend:local` oldu ve `helm test` başarılı geçti.

**Elle rollback** (sorun deploy'dan sonra fark edilirse):

```bash
helm -n mern history mern                       # hangi revizyon, hangi image tag'i
helm -n mern rollback mern <revizyon> --wait
```

Alternatif olarak CI'da eski bir commit'in workflow çalışması yeniden başlatılabilir; her image'ın değişmez bir `sha-<7>` etiketi olduğu için aynı içerik tekrar kurulur. Kalıcı çözüm `git revert` ile yeni bir sürüm çıkarmak.

**Önceki sürümün güvenli şekilde devreye alındığının doğrulanması:**
1. `kubectl -n mern rollout status deploy/mern-backend` tamamlanmalı ve pod'lar `Ready` olmalı.
2. `kubectl get deploy -o wide` ile image tag'inin beklenen sürüm olduğu kontrol edilmeli; `/api/healthcheck` içindeki `version` alanı da aynı sürümü göstermeli.
3. `helm test mern -n mern` geçmeli.
4. Grafana'da 5xx oranı ve p95 gecikme eski seviyesine dönmeli; Alertmanager'da açık `Mern*` alarmı kalmamalı.
5. Hatalı sürüm veriyi bozduysa: [`docs/backup-restore.md`](docs/backup-restore.md) ile hatadan önceki yedeğe dönülür.

---

## 12. Ölçeklenebilirlik ve Darboğazlar

**Cevap:**

Not: Yük testi yapılmadı. Aşağıdakiler mevcut kaynak tanımlarına ve mimariye dayanan bir değerlendirme.

**İlk darboğaz: MongoDB** ve onun bulunduğu tek node.
- Tek bir instance var (CPU request 100m, bellek limiti 1Gi, WiredTiger cache 0.25 GB, local-path disk).
- Yatay ölçeklenemiyor; backend ise HPA ile 4'e çıkabiliyor.
- `GET /api/record` her çağrıda en fazla 100 kayıt döndürüyor ve UI sayfalama yapmıyor. Bu yüzden 10 kat trafikte en pahalı yol, liste sorgusu ve bunun Mongo'daki CPU ve bellek etkisi olur.

**İkinci darboğaz: node kapasitesi.** HPA'nın üst sınırı 4 pod; asıl sınır tek node'un 4 CPU / 6 GB'ı. Node'da yer kalmazsa yeni pod'lar `Pending` bekler.

**Neye göre ölçeklenir:**

| Bileşen | Metrik | Eşik / aksiyon |
| --- | --- | --- |
| backend | CPU kullanımı / request (HPA) | %70 → yeni pod (şu an 2–4). Node.js tek çekirdek kullandığı için CPU iyi bir sinyal. Ek olarak RPS/pod ve p95 gecikme (`http_request_duration_seconds`) > 300 ms ise KEDA ya da custom metrics ile ölçekleme. |
| backend | Event loop gecikmesi (`backend_nodejs_eventloop_lag_seconds`) | > 100 ms ise CPU'ya takılmış demektir. |
| frontend | RPS, CPU | nginx çok ucuz; 2 replika genelde yeter, HPA CPU %70. |
| MongoDB | Bağlantı sayısı, opcounters, WiredTiger cache dolu/kirli oranı, query targeting (taranan/döndürülen), disk IOPS ve gecikme | Cache > %80 ya da disk gecikmesi artarsa dikey büyütme (RAM, cache); okuma ağırlıklıysa replica set + secondary okumaları; sonra index (ör. liste sıralaması için) ve sayfalama. Yazma ağırlıklıysa sharding en son seçenek. |
| node | Allocatable CPU/bellek, `Pending` pod'lar | Cluster Autoscaler / Karpenter (yönetilen cluster'da). |

**Veritabanı bağlantıları:** Her backend pod'u en fazla `MONGODB_MAX_POOL_SIZE=20` bağlantı açıyor. 4 pod × 20 = 80 bağlantı; Mongo için sorun değil. Ama HPA üst sınırı artırılırsa `maxReplicas × maxPoolSize` toplamı Mongo'nun bağlantı ve bellek bütçesine göre hesaplanmalı (her bağlantı yaklaşık 1 MB). Ölçekleme sorunu çözmek yerine Mongo'yu boğabilir.

**Bağımlı servisler:**
- **GitHub API** trafikten etkilenmiyor (ETL saatlik ve bağımsız). Ama rate limit'i var: token olmadan saatte 60 istek; owner sayısı artarsa token şart.
- **Traefik** tek replika; yüksek trafikte 2+ replika ve PDB gerekir.
- **Prometheus** metrik kardinalitesi: `route` etiketi şablon yoluyla (`/api/record/:id`) tutuluyor, gerçek id'lerle değil; trafik artınca metrik sayısı patlamaz.

**Doğrulama için:** k6 ile kademeli yük testi (ör. 10 → 100 → 1000 RPS), Grafana'da p95, 5xx ve Mongo metriklerinin izlenmesi. Bu bir sonraki adım.

---

## 13. Logging, Monitoring ve Alarm Yönetimi

**Cevap:**

Ayrıntılar: [`docs/monitoring.md`](docs/monitoring.md).

**Loglar:** Bütün bileşenler stdout'a satır başına bir JSON yazıyor.
- **backend:** `ts, level, service, msg, request_id, method, route, status, duration_ms`. Hatalar stack trace ile stderr'e gidiyor; istemciye stack dönülmüyor.
- **frontend (nginx):** JSON access log; her isteğe bir `X-Request-ID` atıyor ve backend'e iletiyor. Böylece bir istek iki katmanda aynı id ile bulunabiliyor.
- **ETL:** Her çalışmanın sonunda tek satırlık özet: `fetched, inserted, updated, unchanged, documents_in_collection, distinct_repo_ids, duplicates, errors, duration_seconds`. Özet ayrıca `etl_runs` collection'ına yazılıyor.
- **backup ve restore:** Her adım için log; özette dosya, boyut, belge sayısı, süre ve sha256.

**Metrikler:**
- Backend `/metrics`: `http_requests_total`, `http_request_duration_seconds` (histogram), `backend_mongodb_up`, Node.js süreç metrikleri.
- kube-state-metrics: hazır replika sayısı, Job başarısı ve başarısızlığı, CronJob'un son başarılı çalışması, container restart sayısı.
- Grafana "MERN stack" dashboard'unda 10 panel var: hazır backend pod'ları, MongoDB'ye erişim, 5xx oranı, son başarılı ETL, son başarılı yedek, statüye göre RPS, route'a göre p50/p95, hazır replikalar, bellek ve restart'lar, açık alarmlar.

**Alarmlar** (8 adet, [`templates/monitoring.yaml`](infra/helm/mern-stack/templates/monitoring.yaml)):

| Alarm | Seviye |
| --- | --- |
| `MernBackendDown` | critical |
| `MernDatabaseUnreachable` | critical |
| `MernBackendHighErrorRate` | critical |
| `MernBackupFailed` | critical |
| `MernBackupTooOld` | critical |
| `MernEtlStale` | critical |
| `MernEtlJobFailed` | warning |
| `MernPodCrashLooping` | warning |

Her alarmda ilk bakılacak komutları içeren bir `runbook` açıklaması var. Critical alarmlar `critical` receiver'ına yönlendiriliyor.

**Gerçekten tetiklenip ölçüldü** ([`infra/monitoring/alert-demo.sh`](infra/monitoring/alert-demo.sh)):

| Senaryo | Alarm | Tetiklenme | Kapanma |
| --- | --- | --- | --- |
| Backend 0 replikaya indirildi | `MernBackendDown` | 131 sn | 60 sn |
| Yanlış parolayla yedek alındı | `MernBackupFailed` | 61 sn | 60 sn |
| Var olmayan bir GitHub kullanıcısıyla ETL çalıştırıldı | `MernEtlJobFailed` | 40 sn | 62 sn |

Ayrıca soru 10'daki DB kesintisinde `MernDatabaseUnreachable` tetiklendi.

**Bir incident'ta bakış sırası:**
1. **Alertmanager / açık alarmlar:** Ne bozuk ve ne zamandan beri? Alarmdaki runbook ilk komutları veriyor.
2. **Grafana "MERN stack":** Hazır pod sayısı, `MongoDB reachable`, 5xx oranı, p95 gecikme. Sorun API'de mi, DB'de mi, yoksa yalnızca arka plan işlerinde mi?
3. **Son değişiklik var mı?** `helm -n mern history mern`. Hatalar deploy'la başladıysa hemen rollback (soru 11).
4. **Kubernetes durumu:** `kubectl -n mern get pods`, `get events --sort-by=.lastTimestamp` (OOMKilled, probe hataları, image pull, Pending).
5. **Loglar:** Hatalı bir isteğin `request_id`'si ile frontend ve backend logları; ETL ya da yedek için ilgili Job'un logu.

---

## 14. Güvenlik Riskleri

**Cevap:**

**1. Kimlik doğrulamanın olmaması (F-23).** UI'a erişebilen herkes kayıt oluşturabilir, değiştirebilir ve silebilir.
- *Uygulanan:* Sadece frontend dışarıda. Backend, probe ve metrik uçları kapalı. Girdi doğrulaması (beyaz liste, tip, uzunluk, operatör enjeksiyonuna karşı string zorunluluğu), body limiti, `helmet` başlıkları, CSP, CORS kapalı. Geçersiz id ile çökme (DoS) giderildi.
- *Production:* Ingress önünde OIDC / SSO (oauth2-proxy), rol bazlı yetki, rate limit (Traefik middleware) ve WAF.

**2. Secret'ların ele geçirilmesi.** Veritabanı parolaları, GitHub token'ı ve kubeconfig.
- *Uygulanan:*
  - Repoda, image'larda ve Helm release kaydında secret yok; CI'da Trivy secret taraması var.
  - Bileşen başına en az yetkili Mongo kullanıcısı; uygulama root kullanmıyor.
  - ServiceAccount token'ı bağlanmıyor; parolalar komut satırında görünmüyor.
  - Rotasyon script'i var (soru 9).
  - CI action'ları SHA ile sabitli ve en az yetkiyle çalışıyor; `deploy` job'u fork PR'larında çalışmıyor.
  - kubeconfig'in izni 600.
- *Production:* External Secrets + Vault/KMS, etcd şifrelemesi, kısa ömürlü DB kullanıcıları, GitHub OIDC ile registry/cloud erişimi (statik token yok), self-hosted runner yerine izole ve geçici (ephemeral) runner'lar.

**3. Ele geçirilmiş bir container'dan yayılma ve supply chain.**
- *Uygulanan:*
  - PSA `restricted` zorunlu (privileged pod reddediliyor, test edildi).
  - Bütün pod'lar non-root, salt okunur dosya sistemi, `drop: [ALL]`, seccomp `RuntimeDefault`.
  - default-deny NetworkPolicy. ETL'in çıkışı sadece 443 ve public IP'ler, cluster içi ağlar yasak. Mongo'ya sadece etiketli istemciler bağlanabiliyor.
  - Minimal image'lar: npm, yarn ve pip kaldırıldı; nginx'in kullanılmayan modülleri silindi.
  - Trivy'de üç image'da her seviyede 0 açık. CI'da düzeltmesi olan HIGH/CRITICAL açık push'u engelliyor; Dependabot açık.
- *Production:* Image imzalama (cosign) ve admission'da doğrulama (Kyverno / Sigstore policy-controller), SBOM, runtime tespit (Falco), Ingress'te TLS ve mTLS (service mesh).

Diğer: Yedekler diskte şifrelenmiyor ve kullanıcı hash'lerini de içeriyor. Production'da şifreli storage ya da yüklemeden önce `age`/`gpg` ile şifreleme ([`docs/backup-restore.md` §7](docs/backup-restore.md#7-bilinen-sınırlamalar--known-limitations)).

---

## 15. Python ETL Güncelleme Yaklaşımı

**Cevap:**

**Benzersiz anahtar:** GitHub'ın değişmez sayısal repository kimliği **`repo_id`** (API'deki `id`).
- `full_name` (`owner/repo`) yerine bu seçildi, çünkü repo yeniden adlandırılınca ya da başka bir hesaba taşınınca ad değişir ama `id` aynı kalır. Ad üzerinden eşleştirme bu durumda duplicate üretirdi.
- `full_name` ayrıca sorgu kolaylığı için index'li.

**Nasıl bulup güncelliyor** ([`python-project/ETL.py`](python-project/ETL.py), `load()`):
1. `repo_id` üzerinde **unique index** (`uniq_repo_id`) var. İki çalışma çakışsa bile veritabanı seviyesinde duplicate imkânsız.
2. Her repo için `UpdateOne({"repo_id": id}, {...}, upsert=True)`, toplu olarak `bulk_write` ile:
   - `$set`: güncel alanlar, `last_synced_at`, `last_run_id`
   - `$setOnInsert`: `first_seen_at` (sadece ilk eklemede)
   - `$inc`: `sync_count`
3. Aynı çalışma içinde aynı repo iki kez gelirse (sayfalama sırasında olabilir), önceden tekilleştiriliyor.
4. İçeriğin hash'i saklanıyor; böylece her çalışmada `inserted / updated / unchanged` sayıları ayrı ayrı loglanıyor. Çalışma sonunda `documents_in_collection`, `distinct_repo_ids` ve `duplicates` (= doküman sayısı − farklı repo_id sayısı) da loglanıyor.

**Kanıt:**
- İlk çalışma: `inserted: 81`.
- Sonraki çalışma: `inserted: 0, unchanged: 81, duplicates: 0`.
- Değişen repolar olduğunda (ör. yıldız sayısı): `updated: 22, unchanged: 59`, koleksiyonda yine 81 doküman, `duplicates: 0`.
- Ekran görüntüleri: `docs/screenshots/10-etl-first-load.png` ve `11-etl-update-without-duplicate.png` ([`TESLIM_KANITLARI.md` §4](TESLIM_KANITLARI.md#4-python-etl)).
- Otomatik test: [`tests/test_integration.py`](python-project/tests/test_integration.py), gerçek MongoDB'de iki çalışma sonrası duplicate olmadığını CI'da doğruluyor.

---

## 16. Backup ve Restore Yaklaşımı

**Cevap:**

Runbook: [`docs/backup-restore.md`](docs/backup-restore.md). Kanıtlar: [`TESLIM_KANITLARI.md` §6](TESLIM_KANITLARI.md#6-backup-ve-restore).

| | |
| --- | --- |
| **Yöntem** | Mantıksal yedek: `mongodump --archive --gzip`. Sadece `backup` rolü olan ayrı bir kullanıcıyla, Kubernetes CronJob'u `mern-backup` olarak çalışıyor. Elle yedek de aynı CronJob'dan üretiliyor (`infra/scripts/mongo-backup.sh backup`). |
| **Saklama konumu** | Ayrı bir PVC: `mern-backups` (2Gi). `helm.sh/resource-policy: keep` sayesinde `helm uninstall` yedekleri silmiyor. Her arşivin yanında bir `.sha256` dosyası ve son yedeği gösteren bir `LATEST` dosyası var. Elle cluster dışına kopyalama komutu runbook'ta. |
| **Sıklık** | Saatte bir, her saatin **:30**'unda. ETL :00'da çalıştığı için yazmalarla çakışmıyor. |
| **Retention** | En yeni 168 arşiv, yani **7 gün**. Her başarılı yedekten sonra uygulanıyor (test edildi: `BACKUP_KEEP=2` ile en eski yedek silindi). |
| **RPO** | **≤ 1 saat** |
| **RTO** | **≤ 15 dk** hedef (sorunun fark edilmesi ve karar dahil) |
| **Ölçülen restore süresi** | Restore Job'ı **2 sn**. Uçtan uca **7 sn**. Yazmaları durduran `--stop-app` ile backend'in 0'a inip yeniden hazır olması dahil **13 sn** (86 belge). |
| **Erişim kontrolü** | Ayrı `backup` (sadece okuma) ve `restore` kullanıcıları; PVC'yi sadece backup ve restore Job'ları bağlıyor (restore salt okunur); NetworkPolicy; PSA restricted. |

**Bozuk ya da eksik yedeğe karşı doğrulama:**
- **Yedek alırken:** Dosya önce `.partial` adıyla yazılıyor, ardından iki kontrol yapılıyor: `gzip -t` (sıkıştırma bütünlüğü) ve `mongorestore --dryRun` (arşiv baştan sona okunabiliyor mu). Ancak bunlar geçerse dosya son adına taşınıyor ve `LATEST` güncelleniyor. Yani yarım kalmış bir dump hiçbir zaman "son yedek" olamıyor.
- **Eksik veriye karşı:** Belge ve collection sayıları her yedekte loglanıyor; bir önceki yedeğe göre beklenmedik bir düşüş eksik veri belirtisi.
- **Geri yüklerken:** Önce `sha256sum -c`; checksum tutmazsa veriye hiç dokunulmuyor.
- **Restore sonrası:** `mongorestore`'un "N restored, 0 failed" satırı, kaydın aynı `_id` ile geri gelmesi, index'ler ve `helm test`.
- **Başarısız yedek fark ediliyor:** `MernBackupFailed` ve `MernBackupTooOld` alarmları var; ilki gerçek bir arızayla test edildi.

**Uçtan uca senaryo** ([`infra/scripts/backup-restore-demo.sh`](infra/scripts/backup-restore-demo.sh)), aynı kayıt üzerinde sırayla:
1. Kayıt oluşturuldu.
2. Yedek alındı.
3. `records` collection'ı silindi.
4. API `404` döndü, liste ve Mongo'daki sayım 0.
5. Restore: checksum OK, 86 belge geri yüklendi, 0 hata.
6. Kayıt aynı `_id` ve aynı içerikle geri geldi.

**Production'da farklı olarak:**
- **3 üyeli replica set + Percona Backup for MongoDB** (ya da Atlas yedekleri): Sürekli oplog yedeği ile **point-in-time recovery**; RPO saatten dakikalara iner. Yedek bir secondary'den alınır, primary'ye yük binmez.
- **Cluster ve bölge dışında, değiştirilemez kopya:** Object storage'a (S3 / MinIO) yükleme; versioning ve Object Lock ile fidye yazılımına ve yanlışlıkla silmeye karşı koruma; ayrı bir hesap ve ayrı bir retention (ör. 7 gün saatlik, 4 hafta günlük, 12 ay aylık).
- **Şifreleme:** SSE-KMS ya da yüklemeden önce istemci tarafında şifreleme.
- **Otomatik restore testi:** Ayda bir, arşivi geçici bir veritabanına geri yükleyip belge sayısını karşılaştıran ve sonucu metrik olarak yayınlayan bir Job. Böylece RTO trendi de izlenir.
- **PVC doluluk alarmı** (CSI tabanlı bir StorageClass ile).

---

## Ek Notlar

**Cevap:**

- **Doğrulama yaklaşımı:** Dokümanlardaki sayıların hepsi bu ortamda yapılan gerçek çalıştırmalardan geliyor (2026-11-25/26): alarm süreleri, restore süresi, DB kesintisi, hatalı deploy, parola rotasyonu. Çalıştırılmayan şeyler açıkça belirtildi (yük testi, CI'da Cypress, GitHub üzerinde pipeline'ın deploy aşaması için self-hosted runner).
- **Test sırasında bulunan ve düzeltilen kendi hatalarım:** Alarm etiketlerinin kaybolması (CI'a kontrol eklendi); DB kesintisinde nginx'in HTML 502 döndürmesi (JSON 503'e çevrildi); yedek script'inde retention'ı bozan bir shell ayarı. Hepsi [`docs/findings.md`](docs/findings.md) ve [`docs/monitoring.md`](docs/monitoring.md)'de anlatılıyor.
- **Uygulanan üst kriterler:**
  - Helm (ortam değerleri ayrı)
  - HPA, PDB, `maxUnavailable: 0` ile rolling update
  - Prometheus, Grafana ve doğrulanmış alarm senaryoları
  - NetworkPolicy, Trivy image/config/secret taraması, Dependabot
  - Zamanlanmış otomatik yedek ve yedeğin otomatik doğrulanması
  - `--atomic` ile otomatik rollback ve isteğe bağlı elle onay (GitHub environment)
- **Sonraki adımlar (öncelik sırasıyla):**
  1. Yedeğin object storage'a yüklenmesi ve şifrelenmesi
  2. Ingress önünde OIDC
  3. cosign ile image imzalama ve SBOM
  4. k6 yük testi ve HPA eşiklerinin buna göre ayarlanması
  5. Terraform ile VM/cluster kurulumu
  6. Argo CD ile GitOps ve staging → production akışı
