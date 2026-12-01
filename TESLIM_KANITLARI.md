# TESLİM KANITLARI

Teslimin başarılı şekilde tamamlanmış sayılabilmesi için çalışan sisteme ait ekran görüntülerini `docs/screenshots/` klasörüne ekleyin ve aşağıdaki maddelerde ilgili dosya yolunu belirtin.

Ekran görüntülerinde gerçek credential, token, parola, private key veya hassas bağlantı bilgileri görünmemelidir.

> **Ortam:** Windows 11 → WSL2 Ubuntu 24.04 → k3s v1.37.2. Namespace `mern`, Helm release `mern`, erişim `http://mern.local` (Traefik ingress).
> **Terminal görüntülerinin yeniden üretilmesi:** Her terminal görüntüsünün altında onu üreten komut yazıyor. Komutların çoğu [`infra/scripts/evidence.sh`](infra/scripts/evidence.sh)'in bir adımı. Hepsi WSL içinde, repo kökünden çalıştırılıyor.
> **Gizli bilgi:** Görüntülerde parola ya da token yok. Script'ler parolaları ekrana basmıyor; Mongo komutlarında sadece `$MONGO_..._PASSWORD` gibi değişken adları görünüyor.

## 1. Web Uygulaması

### 1.1 Ana sayfa

- **Görsel:** `docs/screenshots/01-web-home.png`
- **Açıklama:** `http://mern.local/` ana sayfası Traefik ingress üzerinden açılıyor. "API Status" kutusundaki `{"message":"OK","db":"up",...}` satırı, isteğin frontend → nginx `/api` proxy'si → backend → MongoDB yolunun tamamından geçtiğini gösteriyor.

### 1.2 Create işlemi

- **Form görseli:** `docs/screenshots/02-record-create-form.png`
- **Başarılı sonuç görseli:** `docs/screenshots/03-record-created.png`
- **Açıklama:** "Create Record" formu doldurulup gönderiliyor (`POST /api/record` → `201`). Kayıt oluşturulunca uygulama `/records` listesine dönüyor; yeni kayıt listede görünüyor. Hata durumunda form temizlenmiyor ve hata mesajı gösteriliyor (bulgu F-09).

### 1.3 Edit işlemi

- **İşlem öncesi görsel:** `docs/screenshots/04-record-edit-before.png`
- **İşlem sonrası görsel:** `docs/screenshots/05-record-edit-after.png`
- **Açıklama:** Aynı kaydın edit sayfası açılıyor ve bir alan değiştiriliyor (ör. Level: Junior → Senior). Kaydedince (`PATCH /api/record/:id` → `200`) listede yeni değer görünüyor. PATCH, yalnızca gönderilen alanları güncelliyor.

## 2. Docker

- **Image build görseli:** `docs/screenshots/06-docker-build-and-containers.png`
- **Çalışan container görseli:** `docs/screenshots/06-docker-build-and-containers.png`
- **Açıklama:** Üç uygulama image'ı multi-stage Dockerfile'larla build ediliyor; boyutları backend 275 MB, frontend 105 MB, ETL 104 MB. Ardından Docker Compose yığını açılıyor. `docker compose ps` çıktısında mongo, backend ve frontend `healthy`. Sadece frontend, sadece `127.0.0.1:8080`'de yayınlanıyor; backend ve MongoDB'nin host'a açık portu yok. Son satırdaki healthcheck `"db":"up"` dönüyor.
- **Komut:** `infra/scripts/evidence.sh docker` (bittikten sonra: `docker compose down`)

## 3. Kubernetes

- **Pod/workload durumu:** `docs/screenshots/07-kubernetes-workloads.png`
- **Service ve varsa Ingress durumu:** `docs/screenshots/08-kubernetes-services-ingress.png`
- **ETL CronJob/Job durumu:** `docs/screenshots/09-etl-cronjob-job.png`
- **Açıklama:**
  - **07:** `mern` namespace'i Pod Security Admission `restricted` seviyesinde. 2 frontend, 2 backend Deployment pod'u ve 1 mongo StatefulSet pod'u `Running`. ETL, backup ve (askıdaki) restore CronJob'ları; Mongo ve yedek PVC'leri (`Bound`); HPA (2–4) ve PDB'ler görünüyor.
  - **08:** Bütün Service'ler `ClusterIP`, `mern-mongo` headless (`None`). Dışarıya açık tek nokta `mern.local` Ingress'i. Her Service'in hazır endpoint sayısı ve ingress üzerinden yapılan bir istek (`"db":"up"`) var.
  - **09:** `mern-etl` CronJob'u `0 * * * *` (saatte bir, UTC); saat başı kendiliğinden oluşan Job'lar `Complete`. Son çalışmanın özeti: `status: success, fetched: 81, inserted: 0, updated: 32, unchanged: 49, duplicates: 0`.
- **Komutlar:** `infra/scripts/evidence.sh k8s`, `infra/scripts/evidence.sh network`, `infra/scripts/evidence.sh etl-cronjob`

## 4. Python ETL

### 4.1 İlk veri aktarımı

GitHub repository bilgilerinin MongoDB’ye ilk kez kaydedildiğini gösterin.

- **Görsel veya terminal çıktısı:** `docs/screenshots/10-etl-first-load.png`
- **Açıklama:**
  - `github_etl.repositories` collection'ı boşaltılıyor (veri GitHub'dan yeniden çekilebilir) ve CronJob'dan bir Job çalıştırılıyor.
  - Özet: `fetched: 81, inserted: 81, updated: 0, unchanged: 0, duplicates: 0`.
  - Mongo'da 81 doküman ve 81 farklı `repo_id` var. Index'ler arasında `uniq_repo_id (unique)` görünüyor.
  - Mongo sorguları ETL'in kendi en az yetkili `etl` kullanıcısıyla yapılıyor.
- **Komut:** `infra/scripts/evidence.sh etl-first`

### 4.2 Aynı repository için güncelleme

Aynı repository tekrar işlendiğinde duplicate kayıt oluşmadığını ve mevcut kaydın güncellendiğini gösterin. Mümkünse repository sayısını ve güncellenen alanı aynı kanıt içinde belirtin.

- **Görsel veya terminal çıktısı:** `docs/screenshots/11-etl-update-without-duplicate.png`
- **Kullanılan benzersiz alan:** `repo_id`. GitHub'ın değişmez sayısal repository kimliği; üzerinde unique index var. Yazım `UpdateOne({repo_id}, …, upsert=True)` ile yapılıyor.
- **Açıklama:** Aynı ETL ikinci kez çalıştırılıyor. Çalışmadan önce ve sonra:
  - Doküman sayısı **81 → 81**, farklı `repo_id` **81**, birden fazla dokümanı olan `repo_id` **0**.
  - Özet: `inserted: 0`, `updated: 0`, `unchanged: 81`, `duplicates: 0`.
  - Örnek repo (`kubernetes/.github`, aynı `repo_id`):
    - **Güncellenen alanlar:** `sync_count` 1 → 2, `last_synced_at` ve `last_run_id` yeni çalışmanınki.
    - **Değişmeyen alan:** `first_seen_at` (yalnızca ilk eklemede yazılıyor).
  - GitHub'da değişen repolar olduğunda içerik de güncelleniyor: 09'daki saatlik çalışmada `inserted: 0, updated: 32, unchanged: 49, duplicates: 0`.
- **Komut:** `infra/scripts/evidence.sh etl-update`

## 5. CI/CD

- **Başarılı pipeline görseli:** `docs/screenshots/12-cicd-pipeline-success.png`
- **Build/image/deployment aşamalarını gösteren görsel:** `docs/screenshots/12-cicd-pipeline-success.png`
- **Açıklama:** GitHub Actions'ta `main`'e yapılan push'un workflow çalışması. Görüntüdeki aşamalar:
  1. **Kontroller (paralel):** `backend`, `frontend`, `etl` ve `infra` job'ları. Lint, testler, Helm lint, alarm kuralı kontrolü, shellcheck, Trivy config ve secret taraması.
  2. **Image'lar:** `images` matrix'i ile üç image build ediliyor ve Trivy'den geçip GHCR'a push ediliyor.
  3. **Deploy:** Self-hosted runner kayıtlıysa `deploy` job'u; değilse `DEPLOY_ENABLED` kapalı olduğu için atlanıyor.

  `needs:` zinciri nedeniyle herhangi bir job başarısız olursa sonraki aşamalar başlamıyor. Ayrıntılar: [`docs/ci-cd.md`](docs/ci-cd.md).

## 6. Backup ve Restore

Aşağıdaki altı adımın tamamı kanıtlanmalıdır. Adımların aynı kayıt üzerinde ve sırayla yapıldığı anlaşılmalıdır.

Altı adımın hepsi tek bir script ile, aynı kayıt üzerinde ve sırayla çalıştırıldı: [`infra/scripts/backup-restore-demo.sh`](infra/scripts/backup-restore-demo.sh).
- Script her adımı tarih ve saatle başlatıyor ve sonunda aynı `_id`'yi kontrol ediyor.
- Kayıt: "Backup Demo 093744", `_id` `6b0e6b5b1d283d9a0db36712`. Çalıştırma: 2026-12-01 09:38–09:43 (+03).
- Runbook: [`docs/backup-restore.md`](docs/backup-restore.md).

### 6.1 Kayıt oluşturma

- **Görsel:** `docs/screenshots/13-backup-record-created.png`
- **Açıklama:** Script'in verdiği adla ("Backup Demo 093744") kayıt **arayüzden** (`/create`) oluşturuldu ve listede görünüyor. Script kaydı API'de bulup `_id`'sini (`6b0e6b5b1d283d9a0db36712`) aldı; sonraki adımların hepsi bu `_id` ile yapıldı (16 ve 18'deki terminal çıktılarında görünüyor).

### 6.2 Yedek alma

- **Görsel veya terminal çıktısı:** `docs/screenshots/14-backup-taken.png`
- **Kullanılan yöntem ve komut:** `infra/scripts/mongo-backup.sh backup`. Bu komut `mern-backup` CronJob'undan bir Job oluşturuyor. Job sırasıyla şunları yapıyor:
  1. `mongodump --archive --gzip`
  2. `gzip -t` ve `mongorestore --dryRun` ile doğrulama
  3. sha256 ve `LATEST` dosyalarının yazılması
  4. retention
- **Yedeğin saklandığı konum:** `mern-backups` PVC'si (2Gi, local-path, `helm.sh/resource-policy: keep`), container içinde `/backups/mongo-<UTC zaman>.archive.gz` ve `.sha256`. `mongo-backup.sh list` çıktısı dosyaları, boyutlarını ve `LATEST`'i gösteriyor.
- **Açıklama:** Job loglarında dosya (`mongo-20261201T063936Z.archive.gz`), boyutu (18 KB), belge ve collection sayısı (131 / 3), doğrulama sonucu (`gzip: ok`, `dry_run: ok`), süre (1 sn) ve sha256 görünüyor. `list` çıktısında yeni yedek `latest` olarak görünüyor; listenin geri kalanı saatlik zamanlanmış yedekler.

### 6.3 Collection veya veritabanının silinmesi

- **Görsel veya terminal çıktısı:** `docs/screenshots/15-collection-dropped.png`
- **Açıklama:** `mern_app.records` collection'ı `db.records.drop()` ile siliniyor (`dropped: true`, `collections now: []`).

### 6.4 Verinin kaybolduğunun gösterilmesi

- **Arayüz görseli:** `docs/screenshots/16-data-missing-ui.png`
- **Veritabanı çıktısı:** `docs/screenshots/16-data-missing-after-drop.png`
- **Açıklama:**
  - **Arayüz:** `/records` listesi boş.
  - **Terminal:** `GET /api/record/<id>` → `404`, `GET /api/record` → 0 kayıt; Mongo'da `countDocuments()` → 0, `record found: false`.

### 6.5 Yedekten geri yükleme

- **Görsel veya terminal çıktısı:** `docs/screenshots/17-restore-executed.png`
- **Ölçülen geri yükleme süresi:** Restore Job'ı **1 sn**, Job'ın başlaması dahil uçtan uca **5 sn** (131 belge). Önceki ölçüm: uçtan uca 7 sn; `--stop-app` ile 13 sn.
- **Açıklama:** `infra/scripts/mongo-backup.sh restore latest` komutu askıdaki `mern-restore` CronJob'undan bir Job oluşturuyor. Job önce `sha256sum -c` ile checksum'ı kontrol ediyor, ardından `mongorestore --drop` çalıştırıyor. Logda "131 document(s) restored successfully. 0 document(s) failed to restore." satırı görünüyor.

### 6.6 Verinin geri geldiğinin doğrulanması

- **Arayüz görseli:** `docs/screenshots/18-data-restored-ui.png`
- **Veritabanı çıktısı:** `docs/screenshots/18-data-restored-verified.png`
- **Açıklama:**
  - **Arayüz:** `/records` listesinde aynı kayıt tekrar görünüyor; uygulama çalışır durumda.
  - **Terminal:** `GET /api/record/6b0e6b5b1d283d9a0db36712` → `200`; `_id`, ad ve `createdAt` 6.1'deki kayıtla aynı. Mongo'da kayıt bulunuyor, collection'da yine 6 kayıt var ve index'ler (`_id_`, `name_1`) geri gelmiş.

> Runbook, RPO/RTO hedefleri ve retention süresi `docs/backup-restore.md` içinde dokümante edilmelidir.

Runbook'ta: yöntem, komutlar, saklama konumu, retention (168 arşiv, 7 gün), erişim kontrolü, RPO ≤ 1 saat, RTO ≤ 15 dk ve doğrulama adımları → [`docs/backup-restore.md`](docs/backup-restore.md).

## 7. Logging, Monitoring ve Üst Kriterler

Uyguladığınız logging, monitoring, alarm, Helm, Terraform, güvenlik taraması veya diğer üst kriterlere ait kanıtları ekleyin.

- **Görsel:** `docs/screenshots/19-monitoring-or-upper-criteria.png`
- **Açıklama:** Alertmanager arayüzünde uygulama alarmı açık: `MernEtlJobFailed` (`namespace="mern"`). Bilgisayar açıldıktan sonraki ilk ETL denemesi, ağ ve DNS henüz hazır değilken başarısız oldu; alarm bunu yakaladı ve Alertmanager'a iletti (Job'ın ikinci denemesi başarılı oldu, bkz. 09). `Watchdog`, alarm hattının çalıştığını gösteren ve her zaman açık duran alarm.
  - Kontrollü arıza senaryolarıyla ölçülen süreler: `MernBackendDown` (critical) 131 sn'de tetiklendi, 60 sn'de kapandı; `MernBackupFailed` 61 sn; `MernEtlJobFailed` 40 sn. Ayrıntılar: [`docs/monitoring.md`](docs/monitoring.md#alarm-kanıtı).
- **Komut:** `kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093`, ardından `http://localhost:9093`. Senaryoları tekrar üretmek için: `infra/monitoring/alert-demo.sh A B C`.

## 8. Ek Kanıtlar

- **Görsel:** `docs/screenshots/20-grafana-dashboard.png`
- **Açıklama:** Grafana çalışıyor ve kube-prometheus-stack'in dashboard'ları yüklü (Alertmanager, CoreDNS, Kubernetes compute resources vb.). Uygulamanın kendi "MERN stack" dashboard'u (10 panel: hazır pod'lar, MongoDB erişimi, 5xx oranı, son başarılı ETL ve yedek, RPS, p50/p95 gecikme, açık alarmlar) aynı listede, Grafana sidecar'ı tarafından ConfigMap'ten yükleniyor ([`grafana-dashboard.json`](infra/helm/mern-stack/files/grafana-dashboard.json)). Erişim `kubectl -n monitoring port-forward svc/kps-grafana 3000:80`; parola `grafana-admin` Secret'ında, ekranda görünmüyor.

- **Görsel:** `docs/screenshots/21-security-trivy-psa-netpol.png`
- **Açıklama:** Üç image'ın Trivy taraması her seviyede **0 açık** gösteriyor. Namespace'te PSA `restricted` (enforce ve warn) zorunlu ve 8 NetworkPolicy var (default-deny + izin verilen akışlar).
- **Komut:** `infra/scripts/evidence.sh security`

- **Görsel:** `docs/screenshots/22-helm-atomic-rollback.png`
- **Açıklama:** Hatalı bir sürümün otomatik geri alınması. Backend var olmayan bir image ile deploy edildi; Helm geçmişinde revizyon 18 `failed`, revizyon 19 "Rollback to 17". Deployment'lar eski image'la çalışıyor. Bu sırada API'ye yapılan 93 isteğin 93'ü `200` döndü (bkz. [`CASE_SONU_CEVAPLARI.md` soru 11](CASE_SONU_CEVAPLARI.md#11-hatalı-deployment-ve-rollback)).
- **Komut:** `infra/scripts/evidence.sh rollback`
