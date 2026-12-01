# Bulgular (Findings)

Başlangıç projelerinde tespit edilen production-readiness sorunları, önem seviyeleri, etkileri ve uygulanan çözümler.
Orijinal kod `1b3e06f` (baseline) commit'inde korunmaktadır; tüm değişiklikler `git diff 1b3e06f` ile görülebilir.

## Önceliklendirme kriterleri

| Seviye | Tanım |
| --- | --- |
| **Kritik** | Uygulama hedef ortamda hiç çalışmaz, tek bir istekle servis düşürülebilir veya secret sızıntısı riski vardır. |
| **Yüksek** | Veri bütünlüğü, güvenlik veya operasyon (probe, rollout, izleme) doğrudan etkilenir; kullanıcı hatayı fark etmez. |
| **Orta** | Doğrulama/test/CI yapılamaz, bakım maliyeti artar veya belirli koşullarda hata üretir. |
| **Düşük** | Hijyen, savunma derinliği, kozmetik. |

Değerlendirmede üç eksen kullanıldı: **etki** (kullanıcı/veri/güvenlik), **olasılık** (ne kadar kolay tetiklenir) ve **tespit edilebilirlik** (sessiz mi başarısız oluyor). Sessiz başarısızlıklar bir seviye yukarı alındı.

## Özet

| ID | Seviye | Alan | Bulgu | Durum |
| --- | --- | --- | --- | --- |
| F-01 | Kritik | Frontend | API adresi `http://localhost:5050` olarak 5 yerde sabit | Düzeltildi |
| F-02 | Kritik | Backend | Geçersiz `id` ile tek istek tüm süreci çökertiyor (DoS) | Düzeltildi |
| F-03 | Kritik | Backend | MongoDB'ye bağlanamazsa uygulama açılışta çöküyor, retry yok | Düzeltildi |
| F-04 | Kritik | Güvenlik | Secret dosyası (`config.env`) `.gitignore` dışında; örnek dosya adı uyuşmuyor | Düzeltildi |
| F-05 | Yüksek | Backend | Girdi doğrulaması yok; nesne/operatör ve keyfi alan kaydedilebiliyor | Düzeltildi |
| F-06 | Yüksek | Backend | HTTP durum kodları yanlış (`send().status()`), 404 yerine 200 | Düzeltildi |
| F-07 | Yüksek | Operasyon | Healthcheck DB'yi kontrol etmiyor; liveness/readiness ayrımı yok | Düzeltildi |
| F-08 | Yüksek | Operasyon | Graceful shutdown yok; rolling update sırasında istek kaybı | Düzeltildi |
| F-09 | Yüksek | Frontend | Hatalar yutuluyor; başarısız create "başarılı" gibi yönlendiriyor | Düzeltildi |
| F-10 | Yüksek | Güvenlik | `cors()` tüm origin'lere açık | Düzeltildi |
| F-11 | Yüksek | Bağımlılık | Backend'de kritik/yüksek CVE'ler (`proxy-addr`, `ip`); frontend'de `react-router` open redirect | Düzeltildi |
| F-12 | Yüksek | Gözlemlenebilirlik | Yapılandırılmış log, request id, metrik yok | Düzeltildi |
| F-13 | Yüksek | ETL | ETL yalnızca `GET /` yapıyor; DB yazımı, upsert, hata yönetimi yok | Düzeltildi |
| F-14 | Orta | Backend | Port ve veritabanı adı (`sample_training`) sabit; zaman aşımı yok | Düzeltildi |
| F-15 | Orta | Backend | Liste endpoint'i sınırsız (`find({})`) | Düzeltildi |
| F-16 | Orta | Test | Cypress testi hiç geçemez; Cypress 4 EOL ve production dependency | Düzeltildi |
| F-17 | Orta | Test/CI | Backend `npm test` her zaman `exit 1`; frontend'de test yok | Düzeltildi |
| F-18 | Orta | Frontend | `recordList` effect'i `records.length`'e bağlı, gereksiz yeniden çekme | Düzeltildi |
| F-19 | Orta | Frontend | `App.js`'te başıboş `;`; tanımlı olmayan `react-router` paketinden import | Düzeltildi |
| F-20 | Orta | Bağımlılık | `react-scripts` (CRA) bakımı durmuş; build zincirinde çok sayıda CVE | Kısmen (bkz. kapsam dışı) |
| F-21 | Düşük | Güvenlik | `X-Powered-By` başlığı, güvenlik başlıkları yok, body limiti yok | Düzeltildi |
| F-22 | Kritik | Altyapı | Dockerfile, Kubernetes manifesti, CI/CD, backup, izleme ve alarm yok | Düzeltildi |
| F-23 | Yüksek | Güvenlik | API'de kimlik doğrulama/yetkilendirme yok | Kapsam dışı (azaltma uygulandı) |
| F-24 | Kritik | Bağımlılık | Image taraması (Trivy): nginx 1.30.6'da 4 CRITICAL; `pymongo` 4.15.4'te 3 HIGH; Debian tabanlı ETL image'ında 57 HIGH | Düzeltildi |

## Detaylar

### F-01 — Frontend'de sabit `localhost:5050` (Kritik)
- **Konum:** `client/src/components/{create,edit,recordList,healthcheck}.js`
- **Etki:** Tarayıcı, kullanıcının kendi makinesindeki `localhost:5050`'ye istek atar. Container/Kubernetes ortamında hiçbir API çağrısı çalışmaz. Ayrıca backend'in ayrı bir dış port ile açılmasını ve CORS'un açılmasını zorunlu kılar.
- **Çözüm:** Tüm çağrılar tek bir modülde ([client/src/api.js](../mern-project/client/src/api.js)) toplandı ve göreli `/api` yolu kullanılıyor. Container'da frontend'in nginx'i `/api`'yi backend Service'ine proxy'ler; geliştirmede CRA `proxy` ayarı kullanılır. Backend dışarı açılmaz.

### F-02 — Geçersiz id ile süreç çökmesi (Kritik)
- **Konum:** `server/routes/record.mjs` (`new ObjectId(req.params.id)`)
- **Etki:** `GET /record/abc` → `BSONError` async handler içinde fırlatılır. Express 4 async hataları yakalamaz → *unhandled rejection* → Node ≥15'te süreç sonlanır. Tek bir anonim istek ile servis düşürülebilir.
- **Çözüm:** `parseObjectId` ile 24 karakter hex doğrulaması → `400`. Tüm handler'lar `wrap()` ile merkezi error handler'a bağlandı. `unhandledRejection` loglanıyor. Test: `server/test/app.test.mjs`.

### F-03 — DB bağlantı hatasında açılışta çökme (Kritik)
- **Konum:** `server/db/conn.mjs`
- **Etki:** Bağlantı başarısız olursa `conn` `undefined` kalır ve `conn.db(...)` modül yüklenirken `TypeError` fırlatır → CrashLoopBackOff. MongoDB backend'den birkaç saniye geç açılsa bile (Kubernetes'te olağan) uygulama ayağa kalkmaz. Zaman aşımı olmadığı için istekler ~30 sn asılı kalır.
- **Çözüm:** Sunucu hemen dinlemeye başlar; bağlantı arka planda exponential backoff ile denenir. `serverSelectionTimeoutMS`/`connectTimeoutMS` (varsayılan 3 sn) ile hızlı hata; DB yoksa API `503 + Retry-After`, readiness `503` döner. Liveness DB'ye bağlı değildir (gereksiz restart döngüsünü önler).

### F-04 — Secret yönetimi (Kritik)
- **Konum:** `server/loadEnvironment.mjs`, `.env-example`, `.gitignore`
- **Etki:** Kod `./config.env` dosyasını okuyordu fakat `.gitignore` yalnızca `.env*` dosyalarını hariç tutuyordu → Atlas bağlantı dizesi (kullanıcı/parola) kolayca commit edilebilirdi. Örnek dosya (`.env-example`) ile okunan dosya adı farklıydı.
- **Çözüm:** `loadEnvironment.mjs` kaldırıldı. Konfigürasyon yalnızca ortam değişkenlerinden okunuyor ([server/config.mjs](../mern-project/server/config.mjs)); `.env` sadece `NODE_ENV!=production` iken yüklenir. Production'da `MONGODB_URI` zorunlu. Kökte `.gitignore` ile `.env`, `config.env`, yedek dosyaları hariç tutuldu. Kubernetes'te Secret kullanılacak.

### F-05 — Girdi doğrulaması (Yüksek)
- **Etki:** `req.body.name` gibi alanlar doğrudan kaydediliyordu: nesne (`{"$gt":""}`), sayı, boş değer, çok uzun metin veya `null` kaydedilebiliyordu. Veri bütünlüğü bozulur; sorgu tarafında operatör enjeksiyonuna zemin hazırlar.
- **Çözüm:** [lib/validation.mjs](../mern-project/server/lib/validation.mjs): yalnızca beyaz listedeki alanlar, string tip, trim, 100 karakter sınırı, `level ∈ {Intern, Junior, Senior}`. `express.json({limit:"10kb"})`. `PATCH` gerçek kısmi güncelleme: yalnızca gönderilen alanlar doğrulanıp `$set` edilir, hiç geçerli alan yoksa 400.

### F-06 — Yanlış HTTP durum kodları (Yüksek)
- **Etki:** `res.send(x).status(404)` — yanıt zaten gönderildiği için durum kodu her zaman `200`. Bulunamayan kayıt `200 "Not found"`; create `204` + body (geçersiz). İzleme ve istemciler hataları göremez (5xx/4xx oranı alarmı imkânsız).
- **Çözüm:** `201` create, `200` get/update, `204` delete, `400` doğrulama, `404` bulunamadı, `503` DB yok, `500` diğer; hepsi JSON.

### F-07 — Sağlık kontrolleri (Yüksek)
- **Etki:** `/healthcheck` DB'yi kontrol etmeden her zaman "OK" döner; readiness probe olarak kullanılırsa DB'ye erişemeyen pod'a trafik gönderilir, liveness olarak DB'ye bağlanırsa DB kesintisinde tüm pod'lar gereksiz yere restart olur.
- **Çözüm:** `/healthz` (liveness, süreç sağlığı), `/readyz` (readiness, DB ping + shutdown durumu), `/api/healthcheck` (UI için durum + versiyon). Probe uçları frontend proxy'si üzerinden dışarı açılmaz.
- **Kesinti testinde bulunan ek sorun (2026-11-26):** MongoDB durdurulunca backend ilk ~10 sn kendi `503 + Retry-After` yanıtını döndü; ardından bütün backend pod'ları readiness'tan düştü (beklenen) ve nginx kullanıcıya HTML `502 Bad Gateway` sayfası göstermeye başladı. UI bu yanıttan anlamlı bir mesaj çıkaramıyordu. nginx'e `error_page 502 504` eklendi: hiç hazır backend yokken de JSON `503` + `Retry-After: 5` dönüyor ([`default.conf.template`](../mern-project/client/nginx/default.conf.template)). Tekrar testinde kesinti boyunca bütün yanıtlar JSON 503 oldu, backend pod'larının hiçbiri yeniden başlamadı, MongoDB açılınca API 15 sn'de 200'e döndü.

### F-08 — Graceful shutdown (Yüksek)
- **Etki:** SIGTERM'de süreç anında ölür; rolling update/scale-down sırasında uçuştaki istekler kesilir, DB bağlantıları temiz kapanmaz.
- **Çözüm:** SIGTERM → readiness hemen `503` → `server.close()` → Mongo client kapat → çıkış; `SHUTDOWN_TIMEOUT_MS` sonrası zorla çıkış. Keep-alive zaman aşımı proxy'lerin üzerinde ayarlandı (502 önleme).

### F-09 — Frontend hata yönetimi (Yüksek)
- **Etki:** Create, fetch hata verse de formu temizleyip yönlendiriyordu (kullanıcı veri kaybını fark etmez). Edit'te PATCH sonucu kontrol edilmiyordu. Delete başarısız olsa da satır UI'dan siliniyordu. HTTP 4xx/5xx `fetch` için hata sayılmadığından hiçbiri görünmüyordu.
- **Çözüm:** `apiFetch` `response.ok` kontrol eder ve backend hata mesajını gösterir; create hatada formda kalır ve hata gösterir; başarılı işlemler `/records` listesine döner.

### F-10 — CORS (Yüksek)
- **Etki:** `cors()` her origin'e izin verir; herhangi bir site kullanıcının tarayıcısı üzerinden API'yi çağırabilir.
- **Çözüm:** UI aynı origin'den sunulduğu için CORS varsayılan olarak kapalı; sadece `CORS_ORIGIN` verilirse o origin'lere izin verilir.

### F-11 — Bağımlılık açıkları (Yüksek)
- **Backend:** `proxy-addr` (kritik, IP spoofing), `ip`/`socks` (yüksek). `mongodb` 5 → 6, `express` 4.22'ye güncellendi; `npm audit` → **0 açık**.
- **Frontend (runtime):** `react-router` open redirect (GHSA-wrjc-x8rr-h8h6) → `react-router-dom` 7.x'e yükseltildi (API uyumlu). `npm audit --omit=dev` → **0 açık**.
- Cypress ve test kütüphaneleri `devDependencies`'e taşındı; `react-scripts` da build-time aracı olduğu için `devDependencies`'te.

### F-12 — Loglama ve metrik (Yüksek)
- **Çözüm:** JSON satır loglar (`ts, level, service, msg, request_id, route, status, duration_ms`), `x-request-id` korelasyonu, hatalar stack ile stderr'e (istemciye stack sızdırılmaz). `/metrics` (Prometheus): `http_requests_total`, `http_request_duration_seconds`, `backend_mongodb_up`, Node süreç metrikleri. ETL de JSON log ve çalışma özeti üretir.

### F-13 — ETL (Yüksek)
- **Başlangıç:** `requests.get("https://api.github.com")` ve `print`.
- **Çözüm:** [python-project/ETL.py](../python-project/ETL.py)
  - `GITHUB_OWNERS` ile belirtilen kullanıcı/organizasyonların repoları, sayfalama (`Link` başlığı), timeout, 429/5xx için retry + backoff, rate-limit tespiti, opsiyonel `GITHUB_TOKEN`.
  - Benzersiz anahtar: GitHub'ın değişmez repository kimliği `repo_id` (repo adı değişse/transfer edilse de aynı kalır). `repo_id` üzerinde **unique index** + `bulk_write(UpdateOne(..., upsert=True))`. `first_seen_at` sadece ilk eklemede, `last_synced_at`/`sync_count` her çalışmada güncellenir.
  - İçerik hash'i ile her çalışmada `inserted / updated / unchanged` sayıları ve koleksiyondaki `duplicates` (= doküman sayısı − farklı `repo_id`) loglanır; özet `etl_runs` koleksiyonuna da yazılır.
  - Bir owner başarısız olursa diğerleri işlenir, süreç `exit 1` ile biter (Job failed → alarm).
  - Testler: `pytest` (mongomock) + gerçek MongoDB ile entegrasyon testi (CI).

### F-14 — Sabit port/DB adı, zaman aşımı yok (Orta)
- **Çözüm:** `PORT`, `MONGODB_URI`, `MONGODB_DB`, `MONGODB_MAX_POOL_SIZE`, `MONGODB_TIMEOUT_MS`, `LOG_LEVEL`, `APP_VERSION` ortam değişkenleri. Bağlantı mesajı "Connecting to MongoDB Atlas" yanıltıcıydı, kaldırıldı.

### F-15 — Sınırsız liste sorgusu (Orta)
- **Etki:** Koleksiyon büyüdükçe tüm kayıtlar belleğe alınır; bellek/latency sorunu ve kolay DoS.
- **Çözüm:** `?limit=` (varsayılan 100, en fazla 500) ve deterministik sıralama. UI'da sayfalama kapsam dışı.

### F-16 — Cypress testi (Orta)
- **Etki:** Test kayıt oluşturduktan sonra `/` sayfasında ismi arıyordu; `/` sağlık sayfası olduğu için test hiç geçemezdi. `after()` ilk "Delete" butonuna basarak rastgele bir kaydı siliyordu. URL `localhost:3000` sabitti. Cypress 4 EOL ve `dependencies` içindeydi (production image'ını ~500 MB büyütür).
- **Çözüm:** Cypress 13, `cypress.config.js` (`CYPRESS_BASE_URL` ile herhangi bir ortama), benzersiz kayıt adıyla create → list → edit → delete akışı ve doğrulama hatası senaryosu; test kendi kaydını temizler.

### F-17 — Test/CI yapılamıyor (Orta)
- **Çözüm:** Backend: `node --test` ile birim + HTTP testleri (DB yokken 503/readiness davranışı dahil) ve `TEST_MONGODB_URI` ile CRUD entegrasyon testi. Frontend: Jest/RTL ile render + göreli API testi, `test:ci` script'i, ESLint `--max-warnings=0`.

### F-18, F-19 — Frontend küçük hatalar (Orta)
- `useEffect(..., [records.length])` her ekleme/silmede tekrar istek atıyordu → yalnızca mount'ta.
- `App.js`'te `;<Route ...>` DOM'a metin düğümü basıyordu.
- `useNavigate` `react-router` paketinden import ediliyordu (doğrudan bağımlılık değil, transitive) → `react-router-dom`.

### F-20 — Create React App (Orta, kısmen)
- `react-scripts` 5 artık bakım almıyor; build araç zincirinde (webpack-dev-server, babel vb.) çok sayıda bilinen açık var. Bunlar **yalnızca build zamanında** çalışır, production image'ına girmez (image yalnızca statik dosyalar + nginx içerir). Vite'a geçiş uygulama yeniden yazımına yakın olduğu için kapsam dışında bırakıldı.

### F-21 — HTTP güvenlik başlıkları (Düşük)
- `helmet` ile güvenlik başlıkları, `x-powered-by` kapalı, body limiti 10 kB.

### F-22 — Altyapı eksik (Kritik)
- Dockerfile, `.dockerignore`, Kubernetes manifestleri, CI/CD, backup/restore ve alarm yoktu.
- Eklenenler:
  - Her bileşen için non-root çalışan multi-stage Dockerfile'lar.
  - Helm chart: [`infra/helm/mern-stack`](../infra/helm/mern-stack).
  - GitHub Actions pipeline'ı: [`docs/ci-cd.md`](ci-cd.md).
  - Backup CronJob'u ve restore süreci: [`docs/backup-restore.md`](backup-restore.md).
  - İzleme ve alarmlar (Prometheus, Alertmanager, Grafana; 8 uygulama alarmı): [`docs/monitoring.md`](monitoring.md).

### F-24 — Image ve bağımlılık açıkları (Kritik)
Trivy 0.76.2 ile yapılan ilk taramada:

| Image | Bulgu (düzeltmesi olan HIGH/CRITICAL) | Çözüm |
| --- | --- | --- |
| frontend | `nginx` 1.30.6: 4 CRITICAL, 2 HIGH (HTTP/2, HTTP/3, mail proxy ve resolver'da use-after-free); `zlib`, `brotli`, `curl`, `libxml2` vb. | nginx 1.30.7'nin image'ı henüz yayınlanmadığı için mainline **1.31.7**'ye geçildi. `apk upgrade` eklendi. Kullanılmayan modüller (geoip, image-filter, njs, xslt) ve `curl` image'dan kaldırıldı. |
| etl | `pymongo` 4.15.4: 3 HIGH (BSON decode/encode taşmaları, bağlantı adresinin yönlendirilmesi); `libzstd`. Debian slim tabanında düzeltmesi olmayanlar dahil toplam 57 HIGH. | `pymongo` 4.20.2 ve `requests` 2.34.2'ye yükseltildi. Base image `python:3.12-alpine`'a geçti (216 MB → 104 MB). Çalışma image'ından pip kaldırıldı. |
| backend | Düzeltmesi olan HIGH/CRITICAL yok; image'da gereksiz yarn var. | `apk upgrade` eklendi; npm, npx, corepack ve yarn kaldırıldı. |

- **Sonuç:** Üç image'da da **her seviyede 0 açık** var. Helm chart, Dockerfile'lar ve compose dosyasında HIGH/CRITICAL yanlış yapılandırma yok. Takip edilen dosyalarda secret bulunmadı.
- **Kalıcı önlem:** CI'da, düzeltmesi olan HIGH/CRITICAL bir açık image'ın push edilmesini engelliyor. Dependabot base image'ları ve bağımlılıkları haftalık olarak güncelliyor.
- **Bilinçli kabul edilen LOW/MEDIUM yapılandırma bulguları:**
  - `KSV-0011` (CPU limiti yok): CPU limiti throttling ve gecikme artışına yol açar; bunun yerine request tanımlı ve HPA var.
  - `KSV-0020/21` (UID ≤ 10000): uid'ler upstream image'ların kendi kullanıcılarına ait; root değiller.
  - `KSV-0110` (default namespace): Tarayıcının kendi varsayımından kaynaklanan yanlış alarm; chart release namespace'ine kuruluyor.
  - `KSV-0125` (güvenilir registry): Bu ortamda admission policy yok.

### F-23 — Kimlik doğrulama yok (Yüksek, kapsam dışı)
- API ve UI'da kimlik doğrulama/yetkilendirme yok; erişebilen herkes CRUD yapabilir. Uygulamaya auth eklemek fonksiyonel bir geliştirme olduğu için kapsam dışı bırakıldı. Azaltma: backend dışarı açılmaz, yalnızca Ingress üzerinden UI erişilir; production'da Ingress önünde OIDC (ör. oauth2-proxy) veya SSO önerilir.

## Bilinçli olarak kapsam dışı bırakılanlar

| Konu | Gerekçe |
| --- | --- |
| Uygulamaya kimlik doğrulama eklemek (F-23) | Fonksiyonel geliştirme; case kapsamı deployment/operasyon. Ingress seviyesinde azaltma önerildi. |
| CRA → Vite geçişi (F-20) | Build aracının değişimi; production runtime'ını etkilemiyor. |
| UI'da sayfalama, form UX iyileştirmeleri | Fonksiyonel; API tarafında limit ile risk sınırlandı. |
| TypeScript / kapsamlı test kapsamı | Değer var ama case süresine göre öncelik düşük. |
| Mongo replica set / sharding | Tek node VM ortamında anlamlı HA sağlamaz; production önerisi dokümante edildi. |
