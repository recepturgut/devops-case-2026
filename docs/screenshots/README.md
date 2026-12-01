# Ekran Görüntüleri

Teslim kanıtı olan ekran görüntüleri bu klasörde. Her birinin ne kanıtladığı [`TESLIM_KANITLARI.md`](../../TESLIM_KANITLARI.md)'de açıklanıyor. Görsellerde gerçek credential, token, parola ya da private key bulunmamalı.

## Nasıl üretilir

Terminal komutları WSL içinde (`wsl -d Ubuntu-24.04`), repo kökünden çalıştırılır. Tarayıcı adımlarından önce Windows'ta yönetici PowerShell'de `.\infra\setup\update-hosts.ps1` bir kez çalıştırılmış olmalı.

| Dosya | Ne gösterilecek | Nasıl |
| --- | --- | --- |
| `01-web-home.png` | Ana sayfa, "API Status" kutusunda `"db":"up"` | Tarayıcı: `http://mern.local/` |
| `02-record-create-form.png` | Doldurulmuş "Create Record" formu | `http://mern.local/create`, göndermeden önce |
| `03-record-created.png` | Yeni kaydın göründüğü liste | Gönderdikten sonra açılan `/records` |
| `04-record-edit-before.png` | Aynı kaydın edit sayfası, değişiklikten önce | Listede "Edit" |
| `05-record-edit-after.png` | Değişen değerin göründüğü liste | "Update Record" sonrası `/records` |
| `06-docker-build-and-containers.png` | Image build özeti ve `docker compose ps` (healthy) | `infra/scripts/evidence.sh docker`, sonra `docker compose down` |
| `07-kubernetes-workloads.png` | Namespace (PSA), Deployment, StatefulSet, CronJob, pod'lar, PVC, HPA, PDB | `infra/scripts/evidence.sh k8s` |
| `08-kubernetes-services-ingress.png` | Service'ler, Ingress, hazır endpoint'ler, ingress üzerinden istek | `infra/scripts/evidence.sh network` |
| `09-etl-cronjob-job.png` | `mern-etl` CronJob'u, saatlik Job'lar, son özet | `infra/scripts/evidence.sh etl-cronjob` |
| `10-etl-first-load.png` | Boş collection'a ilk yükleme: `inserted: 81` | `infra/scripts/evidence.sh etl-first` (onay sorar) |
| `11-etl-update-without-duplicate.png` | İkinci çalışma: 81 → 81 doküman, 0 duplicate, `sync_count` 1 → 2 | `infra/scripts/evidence.sh etl-update` (10'dan hemen sonra) |
| `12-cicd-pipeline-success.png` | GitHub Actions: bütün job'lar yeşil | GitHub → Actions → `main`'deki son çalışma |
| `13-backup-record-created.png` | 1. adım: arayüzde oluşturulan kayıt + terminalde `_id` | `infra/scripts/backup-restore-demo.sh` (script kayıt adını verir, arayüzden oluştur) |
| `14-backup-taken.png` | 2. adım: yedek Job'ı ve `list` çıktısı | Demo 2. adımda durduğunda |
| `15-collection-dropped.png` | 3. adım: `dropped: true` | Demo 3. adım |
| `16-data-missing-after-drop.png` | 4. adım, terminal: 404, 0 kayıt | Demo 4. adım |
| `16-data-missing-ui.png` | 4. adım, arayüz: boş liste | Tarayıcıda `/records`'u yenile |
| `17-restore-executed.png` | 5. adım: checksum OK, "restored successfully", süre | Demo 5. adım |
| `18-data-restored-verified.png` | 6. adım, terminal: aynı `_id` ile 200 | Demo 6. adım |
| `18-data-restored-ui.png` | 6. adım, arayüz: kayıt geri geldi | Tarayıcıda `/records`'u yenile |
| `19-monitoring-or-upper-criteria.png` | Alertmanager'da açık `MernBackendDown` (critical) | `kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093` + başka bir terminalde `infra/monitoring/alert-demo.sh A`; alarm açıkken `http://localhost:9093` |
| `20-grafana-dashboard.png` | "MERN stack" dashboard'u | `kubectl -n monitoring port-forward svc/kps-grafana 3000:80`, `http://localhost:3000` |
| `21-security-trivy-psa-netpol.png` | Trivy 0 açık, PSA restricted, NetworkPolicy'ler | `infra/scripts/evidence.sh security` |
| `22-helm-atomic-rollback.png` | Helm geçmişinde `failed` + "Rollback to 17" | `infra/scripts/evidence.sh rollback` |

Grafana parolası için: `kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo`. Parolayı **görüntü alınan pencerede** gösterme.
