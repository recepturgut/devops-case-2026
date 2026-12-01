# Logging, Monitoring ve Alerting

## Bileşenler

| Bileşen | Nerede | Görev |
| --- | --- | --- |
| kube-prometheus-stack 93.11.0 | `monitoring` namespace'i; kurulum [`infra/monitoring/install.sh`](../infra/monitoring/install.sh), ayarlar [`kube-prometheus-stack.values.yaml`](../infra/monitoring/kube-prometheus-stack.values.yaml) | Prometheus, Alertmanager, Grafana, kube-state-metrics, Prometheus Operator |
| ServiceMonitor `mern-backend` | Uygulama chart'ı, [`templates/monitoring.yaml`](../infra/helm/mern-stack/templates/monitoring.yaml) | Backend pod'larının `/metrics` endpoint'inden 30 saniyede bir metrik toplanır |
| PrometheusRule `mern-alerts` | aynı dosya | Uygulamaya özel alarm kuralları |
| Grafana dashboard'u "MERN stack" | [`files/grafana-dashboard.json`](../infra/helm/mern-stack/files/grafana-dashboard.json) | ConfigMap olarak kurulur, Grafana sidecar'ı otomatik yükler |

ServiceMonitor ve PrometheusRule yalnızca Prometheus Operator'ın CRD'leri cluster'da kuruluysa render edilir (`.Capabilities.APIVersions.Has`). Bu sayede chart izleme yığını olmadan da sorunsuz kurulur.

k3s'e özel ayarlar: etcd, scheduler, controller-manager ve kube-proxy k3s binary'sinin içinde çalıştığı için ayrı hedef olarak kazınamaz. Bunların scrape ayarları ve kuralları kapatıldı; açık kalsalar sürekli sahte "target down" alarmları üretirlerdi. node-exporter da kapalı, çünkü hostNetwork ve hostPID gerektiriyor ve uygulama alarmları için gerekmiyor.

## Loglar

Tüm bileşenler **stdout'a satır başına bir JSON nesnesi** yazar; container runtime ve `kubectl logs` bunları toplar.

| Bileşen | Örnek alanlar |
| --- | --- |
| backend | `ts, level, service=backend, msg, request_id, method, path, route, status, duration_ms` (hatalar stderr'e gider) |
| frontend (nginx) | `ts, service=frontend, request_id, method, uri, status, duration_s, upstream_s` |
| etl | `ts, level, service=github-etl, run_id, owner, fetched, inserted, updated, unchanged, duplicates, errors` |
| backup / restore | `ts, level, service=mongo-backup / mongo-restore, file, size_bytes, documents, duration_seconds, sha256` |

nginx her isteğe bir `X-Request-ID` atayıp backend'e iletir. Böylece bir isteği iki katmanın loglarında aynı id ile takip etmek mümkün:

```bash
kubectl -n mern logs -l app.kubernetes.io/name=frontend --tail=200 | grep <request_id>
kubectl -n mern logs -l app.kubernetes.io/name=backend  --tail=200 | grep <request_id>
kubectl -n mern logs job/<etl-job> | jq -c 'select(.msg=="etl run finished")'
```

Production'da loglar Loki ya da OpenSearch'e gönderilmeli (Promtail, Fluent Bit vb.); JSON formatı bunu ek bir parse kuralı yazmadan mümkün kılıyor. Bu kurulumda log toplama sistemi bilinçli olarak eklenmedi (§ Sınırlamalar).

## Metrikler

| Metrik | Kaynak | Anlamı |
| --- | --- | --- |
| `http_requests_total{method,route,status}` | backend | İstek sayısı (RED: rate, errors) |
| `http_request_duration_seconds_bucket{method,route,status}` | backend | Gecikme histogramı (p50/p95) |
| `backend_mongodb_up` | backend | Readiness probe'un son DB ping'i başarılıysa 1 |
| `backend_process_*`, `backend_nodejs_*` | backend | Bellek, event loop, GC |
| `kube_deployment_status_replicas_available`, `kube_statefulset_status_replicas_ready` | kube-state-metrics | Hazır replika sayısı |
| `kube_job_status_failed`, `kube_job_owner` | kube-state-metrics | Hangi CronJob'un hangi Job'u başarısız oldu |
| `kube_cronjob_status_last_successful_time` | kube-state-metrics | CronJob'un son başarılı çalışma zamanı |
| `kube_pod_container_status_restarts_total` | kube-state-metrics | Container yeniden başlama sayısı |

`/metrics` dışarıya açık değil. nginx yalnızca `/api/` yolunu proxy'liyor, ve NetworkPolicy backend'e sadece frontend'den ve `monitoring` namespace'inden gelen trafiğe izin veriyor.

## Alarmlar

| Alarm | Seviye | Koşul | Neden kritik |
| --- | --- | --- | --- |
| `MernBackendDown` | **critical** | Ayakta ve kazınabilir backend pod'u kalmadı, 1 dk | Kullanıcı API'ye hiç ulaşamıyor |
| `MernDatabaseUnreachable` | **critical** | Bütün backend pod'larında `backend_mongodb_up == 0`, 1 dk | Tüm API istekleri 503 dönüyor |
| `MernBackendHighErrorRate` | **critical** | 5xx oranı > %5, 5 dk | Kullanıcıya hata dönülüyor |
| `MernBackupFailed` | **critical** | Son 2 saatte başarısız bir backup Job'u | Geri yüklenebilecek en yeni yedek eskiyor (RPO) |
| `MernBackupTooOld` | **critical** | 2 saattir başarılı zamanlanmış yedek yok | RPO hedefi (1 saat) ihlal edildi |
| `MernEtlStale` | **critical** | 3 saattir başarılı ETL çalışması yok | Repo verisi bayat |
| `MernEtlJobFailed` | warning | Son 1 saatte başarısız bir ETL Job'u | Tek bir başarısızlık; bir sonraki çalışmada düzelebilir |
| `MernPodCrashLooping` | warning | 15 dakikada 3'ten fazla yeniden başlama | Erken uyarı |

Başarısız Job'u bulan sorgu, Job'u `kube_job_owner` üzerinden sahibi olan CronJob'la eşleştiriyor. Bu yüzden hem zamanlanmış hem elle başlatılmış (`kubectl create job --from=cronjob/...`) Job'lar yakalanıyor. Zaman penceresi (1 ya da 2 saat), eski bir başarısız Job geçmişte durduğu sürece alarmın sonsuza kadar açık kalmasını engelliyor.

Her alarmda `summary`, `description` ve ilk kontrol edilecek komutları içeren bir `runbook` açıklaması var.

### Bildirim yönlendirmesi (Alertmanager)

- `severity=critical` alarmlar `critical` receiver'ına gidiyor; tekrar aralığı 1 saat.
- Aynı alarm için açık bir critical varsa, aynı adlı warning bastırılıyor (inhibit kuralı).
- `Watchdog` alarmı ("alarm hattı çalışıyor" sinyali) `null` receiver'ına gidiyor.

Repoda gerçek bir bildirim entegrasyonu **yok**, çünkü webhook URL'si ya da token gerektirir. Production'da `critical` receiver'ına Slack, PagerDuty ya da e-posta ayarı, bir Kubernetes Secret'tan `alertmanager.alertmanagerSpec.secrets` veya bir `AlertmanagerConfig` CRD'si ile bağlanır.

## Erişim

Hiçbir izleme arayüzü dışarı açık değil; erişim port-forward ile:

```bash
kubectl -n monitoring port-forward svc/kps-grafana 3000:80                                  # http://localhost:3000
kubectl -n monitoring get secret grafana-admin -o jsonpath='{.data.admin-password}' | base64 -d; echo
kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-prometheus 9090            # http://localhost:9090/alerts
kubectl -n monitoring port-forward svc/kps-kube-prometheus-stack-alertmanager 9093          # http://localhost:9093
```

Grafana'nın admin parolası `install.sh` tarafından rastgele üretilip `grafana-admin` Secret'ında tutuluyor. Chart'ın herkesçe bilinen varsayılan parolası (`prom-operator`) kullanılmıyor.

## Alarm kanıtı

[`infra/monitoring/alert-demo.sh`](../infra/monitoring/alert-demo.sh) gerçek, kontrollü ve geri alınabilir arızalar üretiyor. Her senaryoda alarmın Alertmanager'a ulaştığını gösteriyor, sonra arızayı düzeltip alarmın kapandığını gösteriyor:

| Senaryo | Yapılan | Beklenen alarm |
| --- | --- | --- |
| A | backend Deployment'ı 0 replikaya indiriliyor | `MernBackendDown` (critical) |
| B | Backup Job'u yanlış DB parolasıyla çalıştırılıyor | `MernBackupFailed` (critical) |
| C | ETL Job'u var olmayan bir GitHub kullanıcısıyla çalıştırılıyor | `MernEtlJobFailed` (warning) |

### Ölçülen sonuçlar (2026-11-26 04:52–04:59 +03)

| Senaryo | Alarm | Alertmanager'a ulaşma süresi | Seviye / receiver | Düzeltmeden sonra kapanma süresi |
| --- | --- | --- | --- | --- |
| A: backend 0 replika | `MernBackendDown` | 131 sn (`for: 1m` + scrape ve değerlendirme aralıkları) | critical → `critical` | 60 sn |
| B: yanlış parolalı yedek | `MernBackupFailed` | 61 sn | critical → `critical` | 60 sn |
| C: var olmayan GitHub kullanıcısı | `MernEtlJobFailed` | 40 sn | warning → `null` | 62 sn |

Yönlendirme `amtool config routes test` ile de doğrulandı: `severity=critical` → `critical`, `severity=warning` → `null`, `Watchdog` → `null`. Demodan sonra yalnızca `Watchdog` açık kaldı; bu beklenen durum.

Demo sırasında bulunan iki hata da düzeltildi:
1. **`namespace` etiketi düşüyordu.** `sum(...) or vector(0)` gibi toplamalar etiketleri düşürüyor; ilk denemede `MernBackendDown` alarmı tetiklendi, ama Alertmanager'a `namespace` etiketi olmadan ulaştı. Artık her kuralda `namespace` sabit bir etiket olarak tanımlı.
2. **`severity` etiketi kayboluyordu.** Bir düzenleme hatası satırı `severity:critical` (iki nokta üst üste'den sonra boşluksuz) haline getirmişti. YAML flow mapping bunu boş bir anahtar olarak okuduğu için etiket sessizce kayboldu, ve `helm lint` ile promtool bunu yakalayamadı. Bu nedenle CI'ya, her alarmda `severity` ve `namespace` etiketinin bulunmasını zorunlu tutan bir kontrol eklendi (`infra` job'u, "Alert rules" adımı).

### WSL'e özgü yanlış alarm

`AlertmanagerClusterCrashlooping` (critical) hiçbir yeniden başlama olmadığı halde tetiklendi. Bunun sebebi bir saat kayması:
- WSL2'de Windows saat senkronizasyonu gerçek zamanı düzeltiyor, ama açılıştan beri geçen süreyi düzeltmiyor. Bu yüzden **tüm** süreçlerin `process_start_time_seconds` değeri dakikada yaklaşık 1 saniye geriye kayıyor (Prometheus, kubelet, apiserver ve coredns'te de ölçüldü). `changes(...[10m]) > 4` koşulu da bu kaymayı yeniden başlama sanıyor.
- Bu kural yalnızca bu ortam için `defaultRules.disabled` ile kapatıldı. Yeniden başlamalar zaten `MernPodCrashLooping` ve `KubePodCrashLooping` kurallarıyla yakalanıyor; bunlar kubelet'in yeniden başlama sayacını kullandığı için saat kaymasından etkilenmiyor.
- Normal bir VM'de bu ayar gerekmez.

## Sınırlamalar

- **Kalıcı depolama yok.** Prometheus verisi emptyDir'de duruyor (3 gün, en fazla 1 GB); pod yeniden başlayınca geçmiş kaybolur. Production'da bir PVC ya da remote_write (Thanos/Mimir) kullanılmalı.
- **Merkezi log toplama yok** (Loki/OpenSearch). Loglar `kubectl logs` ile ve container'ın log rotasyonu süresince erişilebilir.
- **PVC doluluğu izlenmiyor.** `local-path` hostPath tabanlı olduğu için kubelet volume metrikleri üretmiyor; yedek PVC'sinin doluluğu bu yüzden izlenemiyor. CSI tabanlı bir StorageClass ile `kubelet_volume_stats_*` üzerinden alarm eklenebilir.
- **Tek replika.** Alertmanager ve Prometheus birer replika; production'da HA için ikişer replika gerekir.
