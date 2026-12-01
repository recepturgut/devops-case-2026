# Mimari

Bu dosyadaki diyagramlar **Mermaid** ile yazıldı. Diyagramın düzenlenebilir kaynağı bu dosyanın kendisi (aşağıdaki ` ```mermaid ` blokları). GitHub bu blokları doğrudan çizer; yerelde VS Code'un Mermaid önizlemesi ya da https://mermaid.live ile açılıp düzenlenebilir.

## 1. Genel görünüm

Tek node'lu bir k3s cluster'ı (WSL2 içinde Ubuntu 24.04) üzerinde, `mern` namespace'inde Helm ile kurulmuş uygulama ve `monitoring` namespace'inde izleme yığını çalışıyor.

```mermaid
flowchart LR
  user(["Kullanıcı<br/>tarayıcı"])
  gh[("GitHub API<br/>api.github.com:443")]

  subgraph host["Windows host"]
    hosts["hosts dosyası<br/>mern.local → WSL IP"]
  end

  subgraph k3s["k3s cluster (tek node, WSL2 Ubuntu 24.04)"]
    subgraph ks["kube-system"]
      traefik["Traefik Ingress Controller<br/>:80 (dışarıya açık tek nokta)"]
    end

    subgraph mern["namespace: mern  ·  PSA restricted  ·  default-deny NetworkPolicy"]
      ing["Ingress mern<br/>host: mern.local"]
      fesvc["Service mern-frontend<br/>ClusterIP 80→8080"]
      fe["Deployment mern-frontend ×2<br/>nginx (non-root)<br/>SPA + /api reverse proxy"]
      besvc["Service mern-backend<br/>ClusterIP 5050"]
      be["Deployment mern-backend ×2–4 (HPA)<br/>Node.js / Express<br/>/api · /healthz · /readyz · /metrics"]
      mgsvc["Service mern-mongo<br/>headless 27017"]
      mg["StatefulSet mern-mongo ×1<br/>MongoDB 8.0"]
      pvc[("PVC data-mern-mongo-0<br/>2Gi local-path")]
      etl["CronJob mern-etl<br/>her saat :00"]
      bk["CronJob mern-backup<br/>her saat :30"]
      rs["CronJob mern-restore<br/>suspend: true (şablon)"]
      bpvc[("PVC mern-backups<br/>2Gi, helm keep")]
      sec["Secrets<br/>mongo-root/app/etl/backup/restore<br/>github (opsiyonel)"]
    end

    subgraph mon["namespace: monitoring"]
      prom["Prometheus"]
      am["Alertmanager"]
      graf["Grafana<br/>(port-forward ile)"]
      ksm["kube-state-metrics"]
    end
  end

  user -->|"http://mern.local"| hosts --> traefik --> ing --> fesvc --> fe
  fe -->|"/api/* proxy<br/>X-Request-ID"| besvc --> be
  be -->|"app kullanıcısı<br/>readWrite mern_app"| mgsvc
  etl -->|"etl kullanıcısı<br/>upsert repo_id"| mgsvc
  bk -->|"backup kullanıcısı<br/>mongodump"| mgsvc
  rs -.->|"restore kullanıcısı<br/>mongorestore --drop"| mgsvc
  mgsvc --> mg --- pvc
  bk -->|"arşiv + sha256"| bpvc
  bpvc -.->|"salt okunur"| rs
  etl -->|"HTTPS, sadece public IP"| gh
  sec -.->|"env olarak"| be & etl & bk & mg

  prom -->|"/metrics (ServiceMonitor)"| be
  prom --> ksm
  prom -->|"PrometheusRule mern-alerts"| am
  graf --> prom
```

**Dışarıdan erişilebilen tek nokta**, Traefik ingress'in 80 portu (`mern.local`). Backend, MongoDB, Prometheus, Alertmanager ve Grafana'nın hepsi `ClusterIP` (MongoDB headless); hiçbirinde NodePort ya da LoadBalancer yok.

## 2. Bir kullanıcı isteğinin yolu

Örnek: Kullanıcı "Create Record" formunu gönderiyor.

```mermaid
sequenceDiagram
  autonumber
  participant B as Tarayıcı
  participant T as Traefik (Ingress)
  participant N as frontend pod (nginx)
  participant A as backend pod (Express)
  participant M as mern-mongo-0

  B->>T: POST http://mern.local/api/record  (Host: mern.local)
  T->>N: Service mern-frontend → pod :8080
  Note over N: X-Request-ID atanır,<br/>JSON access log
  N->>A: proxy_pass http://mern-backend:5050/api/record
  Note over A: helmet, 10 kB body limiti,<br/>validateRecord (beyaz liste, tip, uzunluk)
  alt doğrulama hatası
    A-->>N: 400 {"error": ...}
  else DB bağlantısı yok
    A-->>N: 503 + Retry-After
  else
    A->>M: insertOne (app kullanıcısı, authSource=admin)
    M-->>A: insertedId
    A-->>N: 201 {"_id": ...}
  end
  N-->>T: yanıt
  T-->>B: yanıt → UI /records listesine döner
```

1. **Tarayıcı → Traefik.** Windows'taki hosts dosyası `mern.local`'ı WSL'in IP'sine yönlendiriyor (`infra/setup/update-hosts.ps1`). İstek k3s'in Traefik ingress controller'ına 80 portundan ulaşıyor.
2. **Traefik → frontend.** `mern` Ingress kuralı tüm yolları `mern-frontend` Service'ine gönderiyor. NetworkPolicy, frontend pod'larına yalnızca `kube-system`'deki Traefik pod'larından gelen trafiğe izin veriyor.
3. **frontend (nginx).** Statik React dosyalarını (`/`, `/static/`) kendisi sunuyor. `/api/` ile başlayan istekleri `mern-backend` Service'ine proxy'liyor ve isteğe bir `X-Request-ID` ekliyor. Tarayıcı backend'i hiç görmüyor; aynı origin olduğu için CORS gerekmiyor.
4. **backend (Express).** Girdiyi doğruluyor, MongoDB'ye yalnızca kendi veritabanında (`mern_app`) `readWrite` yetkisi olan `app` kullanıcısıyla bağlanıyor. Her istek, aynı `request_id` ile JSON log satırı olarak yazılıyor ve Prometheus metriği olarak sayılıyor.
5. **MongoDB.** `mern-mongo-0` pod'u, verisini `data-mern-mongo-0` PVC'sinde tutuyor. NetworkPolicy, 27017 portuna yalnızca `mern-stack.io/mongo-client=true` etiketli pod'lardan (backend, ETL, backup, restore) bağlantıya izin veriyor.

Bir isteği iki katmanda izlemek için: `kubectl -n mern logs -l app.kubernetes.io/name=frontend | grep <request_id>`, aynısı `backend` için.

## 3. Arka plan işleri

| İş | Zaman | Ne yapar | Bağlantıları |
| --- | --- | --- | --- |
| `mern-etl` (CronJob) | Her saat :00 (UTC) | `GITHUB_OWNERS`'taki kullanıcı/organizasyonların repolarını GitHub API'den çeker; `github_etl.repositories`'e `repo_id` üzerinden upsert eder. | Çıkış: DNS, MongoDB ve 443 portunda yalnızca public IP'ler (özel ağ aralıkları yasak). |
| `mern-backup` (CronJob) | Her saat :30 (UTC) | `mongodump` → `gzip -t` ve `mongorestore --dryRun` ile doğrulama → sha256 → 168 arşivlik retention. | MongoDB ve `mern-backups` PVC'si. |
| `mern-restore` (askıda CronJob) | Hiç (şablon) | `infra/scripts/mongo-backup.sh restore` bundan bir Job üretir: checksum kontrolü, `mongorestore --drop`. | MongoDB ve `mern-backups` (salt okunur). |
| `mern-test-app` (Helm test pod'u) | Her deploy'dan sonra | frontend üzerinden `/api/healthcheck` çağırıp `"db":"up"` bekler. | frontend Service'i. |

## 4. Ağ politikaları

`mern` namespace'inde varsayılan olarak **her şey yasak** (`mern-default-deny`, hem ingress hem egress). Ardından sadece gereken akışlar açılıyor:

```mermaid
flowchart LR
  traefik["Traefik<br/>(kube-system)"] -->|":8080"| fe["frontend"]
  fe -->|":5050"| be["backend"]
  prom["Prometheus<br/>(monitoring)"] -->|":5050 /metrics"| be
  be -->|":27017"| mg["mongo"]
  etl["etl"] -->|":27017"| mg
  bk["backup / restore"] -->|":27017"| mg
  etl -->|":443 public IP"| gh["GitHub API"]
  test["helm test pod"] -->|":8080"| fe
  all["tüm pod'lar"] -->|":53"| dns["CoreDNS"]
```

| NetworkPolicy | İzin verdiği |
| --- | --- |
| `mern-default-deny` | Hiçbir şey (temel kural) |
| `mern-allow-dns` | Tüm pod'lar → kube-dns (53/UDP, TCP) |
| `mern-frontend` | Traefik ve `frontend-client` etiketli pod'lar → frontend:8080; frontend → backend:5050 |
| `mern-backend` | `backend-client` etiketli pod'lar (frontend) ve `monitoring` namespace'i → backend:5050; backend → mongo:27017 |
| `mern-mongo` | `mongo-client` etiketli pod'lar → mongo:27017 |
| `mern-mongo-clients` | `mongo-client` etiketli pod'lar → mongo:27017 (egress tarafı) |
| `mern-frontend-clients` | `frontend-client` etiketli pod'lar (helm test) → frontend:8080 (egress tarafı) |
| `mern-internet-egress` | `internet-egress` etiketli pod'lar (sadece ETL) → 443, özel IP aralıkları hariç |

## 5. CI/CD akışı

```mermaid
flowchart LR
  dev["git push / PR"] --> gha["GitHub Actions<br/>backend · frontend · etl · infra"]
  gha --> img["images: build → Trivy<br/>(fixable HIGH/CRITICAL varsa dur)"]
  img -->|"sadece main"| ghcr[("GHCR<br/>ghcr.io/&lt;owner&gt;/*:sha-xxxxxxx")]
  ghcr --> runner["self-hosted runner<br/>(WSL, label k3s)"]
  runner -->|"helm upgrade --install --atomic<br/>+ helm test"| cluster["k3s · namespace mern"]
```

Ayrıntılar: [`docs/ci-cd.md`](ci-cd.md).

## 6. Bileşen özeti

| Bileşen | Image | Workload | Replika | Kaynak (request / limit) | Health check |
| --- | --- | --- | --- | --- | --- |
| frontend | `mern-frontend` (nginx-unprivileged 1.31.7 alpine, 105 MB, uid 101) | Deployment | 2 (PDB minAvailable 1) | 20m / 32Mi, limit 128Mi | `/healthz` (nginx) |
| backend | `mern-backend` (node 24 alpine, 275 MB, uid `node`) | Deployment + HPA | 2–4 (CPU %70), PDB 1 | 50m / 96Mi, limit 256Mi | startup + liveness `/healthz`, readiness `/readyz` (DB ping) |
| mongo | `mongo:8.0.38-noble` (resmi image, uid 999) | StatefulSet | 1 | 100m / 384Mi, limit 1Gi | startup/liveness TCP, readiness `mongosh ping` |
| etl | `github-etl` (python 3.12 alpine, 104 MB, uid 10001) | CronJob | — | 50m / 96Mi, limit 256Mi | Çıkış kodu (`exit 1` → Job failed → alarm) |
| backup | `mongo:8.0.38-noble` | CronJob | — | 50m / 128Mi, limit 512Mi | Çıkış kodu + doğrulama adımları |

Bütün uygulama pod'ları: `runAsNonRoot`, `readOnlyRootFilesystem`, `allowPrivilegeEscalation: false`, `capabilities: drop [ALL]`, `seccompProfile: RuntimeDefault`, `automountServiceAccountToken: false`.

## 7. Yerel geliştirme (Docker Compose)

Aynı image'lar Kubernetes olmadan `docker-compose.yml` ile de çalışıyor. Bu yalnızca yerel doğrulama içindir; nihai deployment Kubernetes'tir.

```mermaid
flowchart LR
  b(["tarayıcı"]) -->|"127.0.0.1:8080"| fe["frontend"]
  subgraph web["ağ: web"]
    fe --> be["backend"]
  end
  subgraph data["ağ: data (internal, dışa çıkış yok)"]
    be2["backend"] --> mg["mongo"]
    etl["etl (profile: etl)"] --> mg
  end
  subgraph egress["ağ: egress"]
    etl2["etl"] --> gh["GitHub API"]
  end
```

Sadece frontend, sadece `127.0.0.1:8080`'de yayınlanıyor; backend ve MongoDB'nin host'a açık portu yok.
