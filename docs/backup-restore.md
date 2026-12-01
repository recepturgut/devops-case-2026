# Backup & Restore Runbook

Kanıt ekran görüntüleri [`TESLIM_KANITLARI.md`](../TESLIM_KANITLARI.md) bölüm 6'dan referanslanır.

İlgili dosyalar:

| Dosya | Görev |
| --- | --- |
| [`infra/helm/mern-stack/templates/backup.yaml`](../infra/helm/mern-stack/templates/backup.yaml) | Yedek PVC'si, script ConfigMap'i, `mern-backup` CronJob'u, `mern-restore` Job şablonu |
| [`infra/helm/mern-stack/files/backup.sh`](../infra/helm/mern-stack/files/backup.sh) | Container içinde: dump, doğrulama, checksum, retention |
| [`infra/helm/mern-stack/files/restore.sh`](../infra/helm/mern-stack/files/restore.sh) | Container içinde: checksum kontrolü, `mongorestore --drop` |
| [`infra/scripts/mongo-backup.sh`](../infra/scripts/mongo-backup.sh) | Operatör komutu: `backup`, `list`, `restore` |
| [`infra/scripts/backup-restore-demo.sh`](../infra/scripts/backup-restore-demo.sh) | 6 adımlı uçtan uca kanıt senaryosu |

---

## 1. Yaklaşım / Approach

| | |
| --- | --- |
| Yedekleme yöntemi / Backup method | Mantıksal yedek: `mongodump --archive --gzip`. Tüm instance tek arşive alınır (`local` hariç, `admin` dahil). Doğrulama ve varsayılan geri yükleme uygulama veritabanlarıyla (`mern_app`, `github_etl`) sınırlıdır. |
| Nasıl çalıştırılıyor / Execution method | Kubernetes **CronJob** `mern-backup` (Helm chart'ı). Elle tetikleme: `infra/scripts/mongo-backup.sh backup`. Bu komut aynı CronJob'dan bir Job oluşturur, yani elle alınan yedek de zamanlanmış yedekle birebir aynı şekilde çalışır. |
| Yedeğin saklandığı konum / Backup storage location | Ayrı bir PVC: `mern-backups` (2Gi, `local-path`). Üzerinde `helm.sh/resource-policy: keep` var; `helm uninstall` yedekleri silmez. Dosya adı `mongo-<UTC zaman damgası>.archive.gz`, yanında `.sha256` dosyası ve son yedeği gösteren bir `LATEST` dosyası bulunur. |
| Yedek formatı ve boyutu / Backup format and size | mongodump arşivi, gzip ile sıkıştırılmış. Mevcut veriyle (87 belge, 3 collection) yaklaşık **16 KB**. |
| Sıklık / Frequency | Saatte bir, her saatin **:30**'unda (`30 * * * *`, UTC). ETL :00'da çalıştığı için yedek, ETL yazımıyla çakışmaz. `concurrencyPolicy: Forbid` ile iki yedek aynı anda çalışamaz. |
| Retention süresi / Retention period | En yeni **168 arşiv**, yani saatlik yedeklerle **7 gün**. Bunu `backup.sh` her başarılı yedekten sonra uygular (`backup.keep` değeri). Job geçmişinde 3 başarılı ve 5 başarısız Job tutulur. |
| Şifreleme ve erişim kontrolü / Encryption and access control | **Ayrı Mongo kullanıcıları:** `backup` kullanıcısının yalnızca yerleşik `backup` rolü (okuma) var. `restore` kullanıcısının yalnızca `restore` rolü var ve sadece geri yükleme Job'ında kullanılıyor. Parolalar ayrı Kubernetes Secret'larında; repoda ya da image'larda değiller. **PVC'ye erişim:** PVC'yi sadece backup ve restore Job'ları okuyup yazabiliyor; restore Job'ı ve Mongo pod'u onu salt okunur bağlıyor. **Ağ:** NetworkPolicy gereği Job'lar sadece Mongo'ya bağlanabiliyor. **Pod güvenliği:** Pod'lar non-root (uid 999) ve salt okunur dosya sistemiyle çalışıyor, namespace PSA `restricted` seviyesinde. **Şifreleme:** Arşivler diskte şifrelenmiyor; bkz. §7. |

## 2. Hedefler / Targets

| | Hedef / Target | Ölçülen / Measured |
| --- | --- | --- |
| RPO | **≤ 1 saat** (saatlik yedek) | En kötü durumda son yedekten bu yana geçen süre, yani < 60 dk. Yedek alma süresi: **1–2 sn**. |
| RTO | **≤ 15 dakika**: sorunun fark edilmesi, karar verilmesi, restore ve doğrulama dahil | Restore Job'ının çalışma süresi **2 sn**. Job'ın başlaması ve logların okunması dahil uçtan uca süre **7 sn** (2026-11-26, 86 belge). Yazmaları durduran `--stop-app` ile, backend'in 0 replikaya inip yeniden hazır olması dahil uçtan uca süre **13 sn**. Son ölçüm (2026-12-01, 131 belge): Job 1 sn, uçtan uca **5 sn**. |

Veri hacmi küçük olduğu için ölçülen RTO saniyeler mertebesinde. Hedefteki 15 dakika, sorunu tespit etme ve karar verme gibi insan adımlarını kapsıyor. Veri büyüdükçe restore süresi yaklaşık olarak veri boyutuyla doğrusal artar; aylık restore testi (§7) bu hedefin korunup korunmadığını izlemek için.

## 3. Yedek alma adımları / Backup procedure

Zamanlanmış yedek kendiliğinden çalışır. Elle yedek almak (örneğin riskli bir değişiklikten önce) ve kontrol etmek için:

```bash
export KUBECONFIG=$HOME/.kube/config          # WSL / k3s node

# Yedeği şimdi al: CronJob'dan bir Job oluşturur, bitmesini bekler ve loglarını basar
infra/scripts/mongo-backup.sh backup

# PVC'deki yedekleri listele
infra/scripts/mongo-backup.sh list

# Zamanlanmış çalışmaların durumu
kubectl -n mern get cronjob mern-backup
kubectl -n mern get jobs -l app.kubernetes.io/name=backup
kubectl -n mern logs job/<job-adı>

# Cluster dışına kopya al (off-site, elle). Mongo pod'u /backups'ı salt okunur bağlıyor.
F=$(kubectl -n mern exec mern-mongo-0 -c mongo -- cat /backups/LATEST)
kubectl -n mern exec mern-mongo-0 -c mongo -- cat "/backups/$F"        > "$F"
kubectl -n mern exec mern-mongo-0 -c mongo -- cat "/backups/$F.sha256" > "$F.sha256"
sha256sum -c "$F.sha256"
```

Bir yedek Job'ı şu adımları çalıştırır (her adım JSON log üretir):

1. `mongodump --archive=.<dosya>.partial --gzip`: Yedek yarım kalırsa, geçerli bir yedek gibi görünmesin diye geçici bir isimle yazılır.
2. `gzip -t`: Sıkıştırma bütünlüğünü kontrol eder.
3. `mongorestore --dryRun --nsInclude=<uygulama veritabanları>`: Arşivi baştan sona okur, ama hiçbir şey yazmaz.
4. Dosyanın son adına atomik olarak taşınır, `sha256` dosyası ve `LATEST` yazılır.
5. Retention: En yeni `BACKUP_KEEP` arşivden fazlası silinir.
6. Özet log: Dosya, boyut, belge ve collection sayısı, süre, tutulan/silinen yedek sayısı, sha256.

Herhangi bir adım başarısız olursa yarım dosya silinir, `"backup failed"` logu yazılır ve Job başarısız olur. Bu durum Prometheus alert'ini tetikler (bkz. README, Monitoring).

## 4. Geri yükleme adımları / Restore procedure

```bash
# 1) Hangi yedeğe dönüleceğine karar ver
infra/scripts/mongo-backup.sh list

# 2) (Önerilir) Restore sırasında uygulamanın yazmasını durdur ve en son yedeği geri yükle.
#    --stop-app: backend 0 replikaya iner, restore biter, önceki replika sayısına geri döner.
infra/scripts/mongo-backup.sh restore latest --stop-app

#    Belirli bir yedek:
infra/scripts/mongo-backup.sh restore mongo-20261126T000249Z.archive.gz --stop-app

#    Sadece tek bir veritabanı (örneğin ETL verisine dokunmadan sadece kayıtlar):
infra/scripts/mongo-backup.sh restore latest --only mern_app --stop-app

# 3) Doğrula (§5)
helm test mern -n mern --logs
```

Restore Job'ı şunları yapar:
1. Önce `sha256sum -c` çalıştırır; checksum tutmazsa hiçbir şeye dokunmadan durur.
2. Ardından `mongorestore --drop --stopOnError --nsInclude=<veritabanları>` çalıştırır. Bu komut arşivdeki collection'ları silip index'leriyle birlikte yeniden oluşturur. Arşivde olmayan collection'lara dokunulmaz.

Restore Job'ı, Helm'in kurduğu ve askıda (`suspend: true`) bekleyen `mern-restore` CronJob'undan oluşturulur. Böylece güvenlik ayarları, NetworkPolicy etiketleri ve PVC bağlantısı chart'ta tek yerde tanımlı kalır. Script sadece hangi dosyanın geri yükleneceğini (`RESTORE_FILE`) ekler.

**Boş bir cluster'a felaket kurtarma (DR):**
1. Chart'ı kur (`infra/scripts/deploy.sh`). Secret'lar yeni oluşturulur.
2. Off-site kopyayı yeni `mern-backups` PVC'sine koy. Bunun için PVC'yi bağlayan geçici bir pod oluştur ve `kubectl cp` ile kopyala.
3. `infra/scripts/mongo-backup.sh restore <dosya>` çalıştır.

Uygulama kullanıcıları init script'iyle yeni Secret'lardan oluşturulduğu için `admin` veritabanını geri yüklemeye gerek yoktur.

## 5. Doğrulama / Verification

**Yedek alırken:**
- `gzip -t` sıkıştırmanın bozuk olmadığını gösterir.
- `mongorestore --dryRun` arşivin baştan sona okunabildiğini ve namespace'lerin yerinde olduğunu gösterir.
- `mongodump` çıktısından alınan belge ve collection sayıları loglanır. Bir önceki yedeğe göre beklenmedik bir düşüş, eksik veri belirtisidir.
- Dosya `.partial` adıyla yazılıp ancak bu kontrollerden sonra son adına taşınır. Yani yarım kalmış bir dump hiçbir zaman `LATEST` olamaz.

**Geri yüklerken:**
- `sha256sum -c` dosyanın yedek alındıktan sonra değişmediğini gösterir.
- `mongorestore` sonucunda "N document(s) restored successfully. 0 document(s) failed" satırı görülmeli.

**Restore sonrası uygulama kontrolü:**
- `helm test`: frontend → backend → MongoDB yolu çalışıyor mu (`"db":"up"`).
- API ve UI'da kaydın aynı `_id` ile geri geldiği görülmeli.
- `db.records.getIndexes()` ile index'lerin geri geldiği kontrol edilmeli.

**Test edilen hata durumları (2026-11-26):**
| Senaryo | Sonuç |
| --- | --- |
| Var olmayan bir dosyayı geri yükleme | Job `backup not found` logunu yazıp başarısız oluyor, veriye dokunulmuyor. |
| Retention (`BACKUP_KEEP=2` ile 3 yedek) | `kept: 2`, `removed: 1`: en eski yedek siliniyor. |
| `--only mern_app` | Sadece 3 belge geri yükleniyor, `github_etl` olduğu gibi kalıyor. |

## 6. Uçtan uca test sonucu / End-to-end test result

**Komut:** `infra/scripts/backup-restore-demo.sh`. Etkileşimli terminalde:
- 1. adımda kullanılacak kayıt adını yazıyor ve kaydın **arayüzden** (`http://mern.local/create`) oluşturulmasını bekliyor. Kayıt API'de görününce onun `_id`'siyle devam ediyor.
- Her adımdan sonra ekran görüntüsü almak için duruyor.

Etkileşimsiz çalıştırıldığında (ya da `CREATE_VIA=api` ile) kaydı API üzerinden kendisi oluşturuyor.

**Çalıştırma (ekran görüntüleri bu çalışmadan):** 2026-12-01 09:38–09:43 (+03), namespace `mern`, k3s v1.37.2 (WSL2). Bütün adımlar aynı kayıt üzerinde yapıldı: `_id` `6b0e6b5b1d283d9a0db36712`, adı "Backup Demo 093744".

| # | Adım / Step | Sonuç / Result | Kanıt / Evidence |
| --- | --- | --- | --- |
| 1 | Kayıt oluşturuldu / Record created | Kayıt arayüzden (`/create`) oluşturuldu. Script onu API'de buldu ve `_id`'sini aldı; liste görünümünde kayıt var. | `docs/screenshots/13-backup-record-created.png` |
| 2 | Yedek alındı / Backup taken | `mongo-20261201T063936Z.archive.gz`, 18 KB, 131 belge, 3 collection. gzip ve dryRun kontrolleri OK, 1 sn. `list` çıktısında yedek `latest` olarak görünüyor. | `docs/screenshots/14-backup-taken.png` |
| 3 | Collection/DB silindi / Collection or DB dropped | Root kullanıcıyla `db.records.drop()` → `true`; `getCollectionNames()` → `[]` | `docs/screenshots/15-collection-dropped.png` |
| 4 | Verinin kaybolduğu görüldü / Data confirmed gone | `GET /api/record/<id>` → **404**; `GET /api/record` → 0 kayıt; Mongo'da `countDocuments` → 0, `record found: false`. Arayüzde liste boş. | `docs/screenshots/16-data-missing-after-drop.png`, `16-data-missing-ui.png` |
| 5 | Yedekten geri yüklendi / Restored from backup | Checksum OK, "131 document(s) restored successfully. 0 document(s) failed". Restore Job'ı 1 sn, Job'ın başlaması dahil uçtan uca **5 sn**. | `docs/screenshots/17-restore-executed.png` |
| 6 | Veri geri geldi / Data confirmed back | `GET /api/record/<id>` → 200, aynı `_id`, ad ve zaman damgaları. Collection'da 6 kayıt (silmeden önceki kadar), index'ler `_id_, name_1`. Arayüzde kayıt yeniden görünüyor. | `docs/screenshots/18-data-restored-verified.png`, `18-data-restored-ui.png` |

Aynı senaryo daha önce de çalıştırıldı (2026-11-26 02:58, 86 belge: restore Job'ı 2 sn, uçtan uca 7 sn; `--stop-app` ile 13 sn). Sonuçlar tutarlı.

## 7. Bilinen sınırlamalar / Known limitations

- **Yedek, veritabanıyla aynı diskte duruyor.** `local-path` PVC'si node'un kendi diski; node ya da disk kaybolursa yedek de kaybolur. Production'da arşiv, yedek alındıktan hemen sonra ayrı bir hesap ya da bölgedeki object storage'a yüklenmeli (S3 veya MinIO, versioning ve Object Lock ile) ve bu storage için ayrı bir retention politikası olmalı. Şimdilik §3'teki komutla elle off-site kopya alınabiliyor.
- **Makine kapalıyken yedek alınmıyor.** Cluster, yedekler ve izleme aynı makinede. Bilgisayar ya da WSL kapalı olduğu sürece yedek alınmadı; `14-backup-taken.png`'deki listede görülen saat boşlukları bu dönemler. Aynı sebeple `MernBackupTooOld` alarmı da o sırada çalışamadı. Production'da yedek işi ve izleme, her zaman açık ve birbirinden bağımsız altyapıda çalışır; izleme ayrıca cluster dışından (ör. dead man's switch ile) denetlenir.
- **Diskte şifreleme yok.** Arşivler şifrelenmeden yazılıyor ve `admin` veritabanındaki kullanıcı tanımlarının hash'lerini de içeriyor. Production'da şifreli bir StorageClass ya da KMS kullanan sunucu taraflı şifreleme (SSE-KMS) seçilmeli, veya arşiv yüklenmeden önce `age`/`gpg` ile şifrelenmeli.
- **Point-in-time recovery yok.** Tek node'lu (standalone) Mongo'da `--oplog` kullanılamıyor, bu yüzden en fazla 1 saatlik veri kaybedilebilir. Ayrıca dump sırasında gelen yazmalar, collection'lar arasında küçük tutarsızlıklara yol açabilir. Production'da 3 üyeli bir replica set ile Percona Backup for MongoDB ya da MongoDB Ops Manager kullanılırsa, sürekli oplog yedeği ile RPO dakikalar mertebesine iner.
- **Restore testi elle yapılıyor.** Önerim, ayda bir arşivi `--nsFrom/--nsTo` ile geçici bir veritabanına otomatik olarak geri yükleyen, belge sayısını karşılaştıran ve sonucu metrik olarak yayınlayan bir Job. Bu aynı zamanda RTO trendini de izler.
- **Kapasite.** PVC 2Gi; yedeklerin kapladığı alan × 168 bu sınırı aşmamalı. PVC doluluk oranı için bir alert (kubelet volume metrikleri) eklenmeli.
- **Restore yazmaları geri alır.** Son yedekten sonra yapılan yazmalar kaybolur (RPO). `--stop-app` olmadan yapılan bir restore sırasında gelen istekler kısa süre boş bir collection görebilir; bu yüzden production'da her zaman `--stop-app` kullanılmalı.
