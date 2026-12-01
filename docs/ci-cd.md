# CI/CD

Pipeline: [`.github/workflows/ci-cd.yml`](../.github/workflows/ci-cd.yml) (GitHub Actions).
Bağımlılık güncellemeleri: [`.github/dependabot.yml`](../.github/dependabot.yml).

```mermaid
flowchart LR
  subgraph checks["1 · test ve statik kontroller (paralel)"]
    BE["backend<br/>lint · unit+integration test · npm audit"]
    FE["frontend<br/>lint · jest · build · npm audit"]
    ETL["etl<br/>ruff · pytest (+Mongo)"]
    INF["infra<br/>helm lint · shellcheck<br/>Trivy config + secret"]
  end
  subgraph img["2 · image (matrix ×3)"]
    B["buildx build"] --> S{"Trivy<br/>fixable HIGH/CRITICAL?"}
    S -- "var" --> X["❌ dur"]
    S -- "yok" --> P["GHCR push<br/>(sadece main)"]
  end
  subgraph dep["3 · deploy (sadece main)"]
    D["helm upgrade --install --atomic"] --> T["helm test"]
    D -. "hata" .-> R["otomatik rollback"]
  end
  BE & FE & ETL & INF --> B
  P --> D
```

## Aşamalar ve kapılar

| Job | Ne yapar | Ne zaman durdurur |
| --- | --- | --- |
| `backend` | `npm ci`, `npm run lint`, `npm test`. Testlerin içinde, GitHub Actions'ın `mongo` servis container'ına karşı çalışan CRUD entegrasyon testi de var. Ardından `npm audit --omit=dev --audit-level=high`. | Test, lint ya da production bağımlılığında high/critical açık |
| `frontend` | `npm ci` (Cypress binary'si indirilmez), ESLint (`--max-warnings=0`), Jest, `npm run build`, `npm audit` | Aynı |
| `etl` | `ruff check`, `pytest`. Testlerden biri, upsert'in gerçek Mongo'da duplicate üretmediğini kontrol eden entegrasyon testi. | Aynı |
| `infra` | `helm lint --strict` (iki values dosyasıyla), `helm template`, `shellcheck`. Trivy ile chart, Dockerfile ve compose'da **misconfig** taraması ve repo genelinde **secret** taraması. | HIGH/CRITICAL misconfig ya da repoda secret bulunması |
| `images` | Dört kontrol job'u da geçerse başlar; üç image paralel build edilir. Build cache'i GitHub Actions cache'inde tutulur. **Trivy image taraması** yapılır; tam rapor artifact olarak saklanır. | **Düzeltmesi olan** HIGH/CRITICAL bir CVE bulunursa image push edilmez |
| `deploy` | Yalnızca `main`'e push'ta ve `DEPLOY_ENABLED=true` iken çalışır. Self-hosted runner'da `infra/scripts/deploy.sh` çalıştırır: `helm upgrade --install --atomic --wait`, ardından `helm test`. | Rollout ya da `helm test` başarısız olursa; `--atomic` önceki revizyona otomatik döner |

`needs:` zinciri sayesinde herhangi bir adımın başarısız olması, sonraki aşamaların hiç başlamaması demek. Pull request'lerde push ve deploy adımları atlanır; yani her PR test edilir ve image'ları taranır, ama hiçbir yere yayınlanmaz.

## Image etiketleri

`ghcr.io/<owner>/{mern-backend,mern-frontend,github-etl}` adresine üç etiketle push edilir:
- `sha-<7 karakter>`: Değişmez etiket, deploy bunu kullanır.
- `main`: Branch'in son durumu.
- `pr-<n>`: Yalnızca build edilir, push edilmez.

Push edilen image, **taranan image'ın kendisi**. Önce `load: true` ile yerelde build edilip taranıyor, ardından aynı image `docker push` ile gönderiliyor. Aradaki ikinci bir build, taranandan farklı bir içerik üretme riski taşırdı.

## Güvenlik tercihleri

- **En az yetki:** Workflow varsayılan olarak `contents: read` yetkisiyle çalışıyor. `packages: write` sadece `images` job'unda var.
- **Sabitlenmiş action'lar:** Tüm üçüncü taraf action'lar commit SHA ile sabitlendi; tag yorum satırında duruyor. Bir tag sonradan değiştirilse bile (tj-actions benzeri bir supply chain saldırısı) pipeline etkilenmez. Güncellemeleri Dependabot açıyor.
- **Checkout kimlik bilgisi:** `persist-credentials: false` ile checkout token'ı sonraki adımlara bırakılmıyor.
- **Trivy:** Üçüncü taraf bir action olarak değil, sabit sürümlü resmi image'ı (`aquasec/trivy:0.76.2`) ile çalıştırılıyor.
- **Deploy erişimi:** Deploy job'u fork'tan gelen PR'larda **hiç çalışmıyor**. Dışarıdan gelen kodun self-hosted runner'a, dolayısıyla cluster'a ulaşmasının yolu yok.
- **Secret'lar:** Uygulama secret'ları GitHub'da değil, cluster'da (`create-secrets.sh`). Pipeline yalnızca opsiyonel `GHCR_PULL_TOKEN`'ı biliyor.

## Kurulum (GitHub tarafı)

1. **Repo:** GitHub'da bir repo oluştur (private ya da public). Kodu `main` branch'ine push et; Actions otomatik olarak çalışmaya başlar.
2. **Paket görünürlüğü:** İlk push'tan sonra her paketin ayarlarından (Package settings) görünürlüğü seç.
   - *Public*: Cluster image'ları kimlik bilgisi olmadan çekebilir.
   - *Private*: `read:packages` yetkili bir fine-grained token'ı `GHCR_PULL_TOKEN` adıyla **environment secret** olarak ekle. Deploy job'u bundan cluster'da `ghcr-pull` adında bir image pull secret üretir.
3. **Self-hosted runner (WSL2 içinde, `recep` kullanıcısıyla):**
   - Settings → Actions → Runners → *New self-hosted runner* → Linux x64 adımlarını izle.
   - `./config.sh` çalıştırırken `--labels k3s` ver.
   - Servis olarak kur: `sudo ./svc.sh install recep && sudo ./svc.sh start`.
   - Runner'ın kubeconfig'i `~/.kube/config` olmalı; `kubectl`, `helm`, `jq` ve `openssl` zaten kurulu (`setup-node.sh`).
   - WSL'in boşta kapanmaması için README'deki keepalive notuna bak; aksi halde runner da kapanır.
4. **Environment:** Settings → Environments → `local-k3s` oluştur. İstersen *Required reviewers* ekle; böylece deploy için elle onay gerekir.
5. **Repository variables:**
   - `DEPLOY_ENABLED=true`: Runner hazır olmadan deploy job'u kuyrukta beklemesin diye varsayılan olarak kapalı.
   - Opsiyonel: `INGRESS_HOST` (varsayılan `mern.local`).

## Rollback

| Durum | Ne olur / ne yapılır |
| --- | --- |
| Deploy ya da `helm test` başarısız | `--atomic` önceki revizyona otomatik döner; job kırmızı biter ve teşhis adımı Helm geçmişini ve event'leri basar. |
| Deploy başarılı ama sorun sonradan fark edildi | `helm -n mern history mern`, ardından `helm -n mern rollback mern <revizyon>` |
| Belirli bir commit'e dönmek | O commit'in workflow çalışmasını *Re-run* et; ya da `infra/scripts/deploy.sh infra/helm/mern-stack/values.yaml --set global.imageRegistry=ghcr.io/<owner> --set global.imageTag=sha-<eski>` |
| Kodu geri almak | `git revert <commit>` ile `main`'e push et; pipeline yeni bir sürüm olarak deploy eder. |

## Yerelde aynı kontroller

```bash
# Testler
(cd mern-project/server && npm test)                                   # TEST_MONGODB_URI=... ile entegrasyon testi de çalışır
(cd mern-project/client && CI=true npm run lint && npm run test:ci && npm run build)
(cd python-project && ruff check . && pytest -q)

# Altyapı
helm lint infra/helm/mern-stack --strict
docker run --rm -v "$PWD:/repo" -w /repo rhysd/actionlint:1.7.12 -config-file .github/actionlint.yaml .github/workflows/ci-cd.yml
docker run --rm -v "$PWD:/src:ro" aquasec/trivy:0.76.2 config --severity HIGH,CRITICAL --exit-code 1 /src
docker run --rm -v /var/run/docker.sock:/var/run/docker.sock aquasec/trivy:0.76.2 image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 mern-frontend:local
```

## Bilinen sınırlamalar

- **Tek ortam:** Deploy hedefi tek bir ortam (yerel k3s). Gerçek bir akışta `staging` (her `main` push'unda) ve `production` (tag ya da elle onay) olmak üzere iki ayrı environment ve values dosyası olurdu.
- **Cypress e2e testleri pipeline'da yok.** Bunun yerine `helm test` deploy edilmiş sistemde uçtan uca smoke test yapıyor. Tam e2e testi için deploy'dan sonra Cypress'i ingress'e karşı çalıştıran bir job eklenebilir; bunun için `cypress/e2e/endToEnd.cy.js` hazır.
- **İmza ve SBOM yok.** Image imzalama (cosign, keyless) ve SBOM/provenance attestation eklenmedi. Bir sonraki adım olarak `docker/build-push-action`'ın `sbom`/`provenance` seçenekleri ve deploy öncesinde `cosign verify` önerilir.
