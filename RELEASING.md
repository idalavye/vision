# Vision'ı yayınlama

Yeni bir Vision sürümünün sen hiçbir şey derlemeden Mac'ine nasıl ulaştığı ve bunu mümkün kılan bir defalık kurulum. Süreç Puddle Desktop'ınkiyle aynı mantıkta; farkları bölüm 8'de.

Ekrandaki düğme ve menü adları İngilizce yazıldı; Mac'in ya da GitHub'ın Türkçeyse çevrilmiş karşılıklarını görürsün.

## 1. Ne elde ediyorsun

`vX.Y.Z` adlı bir etiket push edersin. GitHub, Vision'ı kendi Mac'inde derler, Apple sertifikanla imzalar ve notarize eder, sonucu denetler ve bu depoda (`idalavye/vision`) `vX.Y.Z` release'i olarak yayınlar. Release'te üç dosya olur:

| Dosya | Ne için |
| --- | --- |
| `Vision-X.Y.Z-arm64.dmg` | Kurulum: aç, Vision'ı Applications'a sürükle. |
| `Vision-X.Y.Z-arm64.zip` | Aynı uygulama, zip olarak. |
| `SHA256SUMS.txt` | İkisinin sağlama toplamları. |

`Vision.app` kendi içinde her şeyi taşır: Swift uygulaması, çekirdek (`core`) ve onu çalıştıran Node. Kurduğun Mac'te Node kurulu olması gerekmez. Hiçbir Mac'inde sertifika durmaz; imzalayan tek yer GitHub'dır.

## 2. Bir defalık Apple kurulumu

Puddle Desktop için bunu zaten yaptıysan yeniden yapma: Developer ID Application sertifikası uygulamaya değil hesabına aittir, aynı `.p12` Vision'ı da imzalar. Elindeki beş değeri bölüm 3'te bu depoya da ekle, yeter.

İlk kez yapıyorsan (adım 1 için Apple Developer üyeliğinde Account Holder rolü gerekir):

1. **Developer ID Application sertifikasını oluştur.**
   1. **Keychain Access** → **Keychain Access** menüsü → **Certificate Assistant** → **Request a Certificate From a Certificate Authority…**. E-postanı gir, "CA Email Address" alanını boş bırak, **Saved to disk**'i seç ve `.certSigningRequest` dosyasını kaydet.
   2. developer.apple.com → **Account** → **Certificates, Identifiers & Profiles** → **Certificates** → **+** → **Developer ID Application** (G2 Sub-CA) → istek dosyasını yükle → **Download**.
   3. İnen `.cer` dosyasına çift tıkla; login anahtar zincirine kurulur.
   4. Keychain Access'te **My Certificates** → **Developer ID Application: …** satırına sağ tıkla → **Export…** → biçim **Personal Information Exchange (.p12)** → güçlü bir parolayla kaydet. Bu parola `CSC_KEY_PASSWORD`'dür.
   5. Terminal'de dosyayı metne çevirip kopyala: `base64 -i /dosya/yolu/Certificates.p12 | pbcopy`. Kopyalanan metin `CSC_LINK`'tir. Komut hata verirse ya da pano boş kalırsa secret'ı yapıştırma, önce yolu düzelt.
   6. `.p12` dosyasını ve parolasını parola yöneticine koy, sonra sertifikayı anahtar zincirinden ve `.p12`'yi diskten sil. `security find-identity -v -p codesigning` komutu `0 valid identities found` demeli.
2. **Uygulamaya özel parola oluştur.** account.apple.com → **Sign-In and Security** → **App-Specific Passwords** → **+** → adını "Vision notarization" koy. Bu `APPLE_APP_SPECIFIC_PASSWORD`'dür. `APPLE_ID` giriş yaptığın Apple hesabının e-postasıdır.
3. **Team ID'ni bul.** developer.apple.com → **Account** → **Membership details** → **Team ID** (10 karakter). Bu `APPLE_TEAM_ID`'dir.

## 3. Bir defalık GitHub kurulumu

`idalavye/vision` → **Settings** → **Secrets and variables** → **Actions** → **New repository secret**, her satır için bir kez:

| Secret adı | Değer |
| --- | --- |
| `CSC_LINK` | `.p12` dosyasının base64 metni |
| `CSC_KEY_PASSWORD` | `.p12` parolası |
| `APPLE_ID` | Apple hesabının e-postası |
| `APPLE_APP_SPECIFIC_PASSWORD` | uygulamaya özel parola |
| `APPLE_TEAM_ID` | 10 karakterlik Team ID |

İş akışı (`.github/workflows/release.yml`) tam olarak bu beşini kullanır. Biri eksikse koşu ilk adımında durur ve eksik olanın adını söyler. Release'i yayınlamak için ayrı bir token gerekmez: depo açık olduğu için iş akışı kendi `GITHUB_TOKEN`'ıyla bu depoya yayınlar.

## 4. Sürüm çıkarma

Tek bir sürüm numarası var; uygulamayı ve çekirdeği birlikte kapsar ve `core/package.json` içinde durur.

1. Karar: `node scripts/bump-version.mjs --check`. Son `v*` etiketinden beri `app/` ya da `core/` altında (belgeler ve testler hariç) bir şey değişmediyse "no release" der. İlk sürümde numarayı değiştirmez, `core/package.json`'daki sürümü yayınlar.
2. Yükselt: `node scripts/bump-version.mjs` (patch). Daha büyük adım için `--minor` ya da `--major`.
   Aynı komut `CHANGELOG.md`'deki `## Unreleased` bölümünü `## X.Y.Z - tarih` bölümüne çevirir ve üstte boş bir `## Unreleased` bırakır. Bölüm boşsa hiçbir şey yazmadan durur (`--check` de): önce ne değiştiğini yaz (aşağıda "Sürüm notları").
3. Commit et ve etiketle: `git commit -am "chore: bump version to X.Y.Z"`, sonra `git tag vX.Y.Z`.
4. Önce dalı push et: `git push origin main`. Sonra etiketi **tek başına** push et: `git push origin vX.Y.Z`. **Etiketin push'u sürümün kendisidir.** (Puddle'da dal ile etiketi tek komutta push etmek koşuyu başlatmamıştı; o yüzden ikiye böl.)
5. Koşuyu **Actions** sekmesinden izle. Sırası: koruma (etiket, `CHANGELOG.md` bölümü ve secret'lar) → betik testleri ve çekirdeğin smoke testi → sertifikayı geçici anahtar zincirine alma → paketleme, imza, notarization, staple → denetim → paketlenen uygulamanın güncelleme denetimini yerel bir taklit sunucuya karşı sınama → yayın. İmza, notarization ve staple denetimleri geçmeden hiçbir şey yayınlanmaz.

Koşu bir dakika içinde görünmezse uzak etiketi silip yeniden push et: `git push origin :refs/tags/vX.Y.Z`, sonra `git push origin vX.Y.Z`.

### Sürüm notları

Notların tek kaynağı depo kökündeki `CHANGELOG.md`'dir. Biçimi sabittir, çünkü hem betikler hem uygulama okur:

```
## Unreleased

- Uygulamayı kullanan kişi için yazılmış kısa bir satır.

## 0.1.2 - 2026-12-02

- …
```

- Kullanıcının fark edeceği her değişiklik, yapıldığı sırada `## Unreleased` altına tek satır olarak (İngilizce, `- ` ile) yazılır. En yeni sürüm en üsttedir.
- İş akışı o sürümün satırlarını GitHub release'inin açıklamasına koyar; GitHub'ın "Full Changelog" bağlantısı altında kalır. Uygulama "güncelleme var" penceresinde bu açıklamayı, bağlantıdan önceki kısmıyla gösterir.
- `package.sh` dosyayı uygulamanın içine kopyalar; kurulumdan sonraki "What's new" penceresi internetsiz çalışır.
- Bir sürümün notlarını görmek için: `node scripts/changelog.mjs --notes X.Y.Z`.

Release adlarını değiştirme: uygulama güncellemeyi `vX.Y.Z` etiketinden, `Vision-X.Y.Z-arm64.dmg` ve `SHA256SUMS.txt` dosya adlarından tanır. Pre-release işaretli ya da `-beta` gibi ekli etiketli release'ler kimseye önerilmez.

## 5. Her Mac'te ilk kurulum

1. Releases sayfasından `Vision-X.Y.Z-arm64.dmg` dosyasını indir, aç ve **Vision**'ı **Applications**'a sürükle.
2. Vision'ı Applications'tan aç. Notarize edilmiş sürümde Gatekeeper uyarısı çıkmaz.
3. AI anahtarını ilk kaydettiğinde ya da okuduğunda macOS Keychain için sorarsa **Always Allow**'u seç. Sonraki sürümler aynı imzayı taşıdığı için yeniden sormaz.
4. Verilerin `~/.vision` klasöründedir ve sürümler arasında yerinde kalır.

Yeni sürüm çıktığında Vision haber verir (üst çubukta küçük bir ok ve bir macOS bildirimi). **Install and relaunch** zip'i indirir, `SHA256SUMS.txt`, imza ve notarization ile doğrular, kurulu uygulamanın yerine koyar ve yeniden açar. Vision yerine yazamıyorsa (örneğin doğrudan disk imajından çalışıyorsa) nedenini söyler ve disk imajını indirmeyi önerir. Ayrıntılar: [docs/updates.md](docs/updates.md).

## 6. Paketi kendi Mac'inde denemek

```bash
app/scripts/package.sh
```

Sertifika olmadan, ad-hoc imzayla aynı paketi üretir ve dosyaların durduğu klasörü yazar (`app/.build/release-out`). Paketlemeyi denemek içindir: bu kopya yalnızca derlendiği Mac'te sorunsuz açılır, başkasına verilmez.

Uygulama ikonu `app/Resources/AppIcon.icns` dosyasıdır ve uygulamanın kendi çizdiği işaretten üretilir. Çizimi değiştirirsen `app/scripts/make-icon.sh` ile yeniden üret ve commit et.

### Disk imajının görünümü

`package.sh`, dmg'yi `app/scripts/make-dmg.sh` ile yapar: diskin kendi ikonu olur ve açılan pencere sabit boyutlu, çizilmiş arka planlıdır; solda Vision, sağda Applications durur.

- Arka plan ve disk ikonu `app/Resources/installer/` içindedir; ikisini de uygulama çizer (`app/Sources/Vision/InstallerArt.swift`). Çizimi değiştirirsen `app/scripts/make-installer-art.sh` ile yeniden üret ve commit et. Onaya göstermek için PNG kopyaları `docs/images/installer/` altına yazılır; `window.png` ise gerçek Finder penceresinin elle alınmış görüntüsüdür.
- Pencere düzenini (`.DS_Store`) `app/scripts/dmg/layout.py` doğrudan yazar. Finder'a AppleScript ile komut verilmez: GitHub runner'ında ekran başında kimse ve otomasyon izni yoktur. Ek bir araç da kurulmaz; betik yalnızca Xcode ile gelen `/usr/bin/python3`'ün standart kütüphanesini kullanır, o yüzden iş akışında ek adım yoktur.
- İkon konumları hem `layout.py`'de hem `InstallerArt.swift`'te yazılıdır; birini değiştirirsen ötekini de değiştir.
- Düzeni değiştirdikten sonra paketi derle, dmg'yi aç ve pencereye bak. `.DS_Store` biçimi Apple'ın belgelediği bir biçim değildir; yeni bir macOS sürümünde de bir kez gözle kontrol et.
- Adımlardan biri başarısız olursa paketleme durur; süssüz bir dmg'ye düşülmez.
- `.dmg` dosyasının kendisine ikon verilmez: o ikon dosyanın verisinde değil macOS'a özgü ek bilgilerinde durur ve releases sayfasından indirirken kaybolur.

## 7. Sorun giderme

- **Koruma adımı başarısız:** ya etiket `core/package.json` sürümüyle uyuşmuyor, ya `CHANGELOG.md`'de o sürümün satırı yok, ya da bir secret eksik; hangisi olduğunu adıyla yazar.
- **Notarization reddedildi:** koşu kaydında Apple'ın günlüğü yazılır. Neredeyse her zaman yanlış uygulamaya özel parola ya da Team ID'dir; imzasız kalmış bir ikili dosya da olabilir (günlük yolunu söyler).
- **Başarısız koşu:** hiçbir şey yayınlanmamıştır. Nedeni düzelt, etiketi sil (`git tag -d vX.Y.Z && git push origin :refs/tags/vX.Y.Z`), yeniden etiketle ve etiketi tek başına push et. Yarıda kalmış bir taslak release, releases sayfasından elle silinir.

## 8. Puddle Desktop'tan farkları

- **Aynı depoda yayınlanır.** Puddle'ın kaynağı özel olduğu için ayrı bir açık depoya yayınlıyordu; Vision'ın deposu açık, ayrı depo ve `RELEASES_TOKEN` yok.
- **Güncelleme kendiliğinden yapılmaz.** Vision yalnızca sen **Install and relaunch** dediğinde kurar; ayrı bir güncelleme kütüphanesi ya da arka plan hizmeti yok. Kurulum için release'de zip'in ve onun `SHA256SUMS.txt` satırının bulunması gerekir.
- **electron-builder yok.** İmza ve notarization doğrudan `codesign` ve `notarytool` ile `app/scripts/package.sh` içinde yapılır.
- **Uygulama kimliği `com.idalavye.vision`.** İlk sürümden sonra değiştirme: Keychain izinleri ve macOS'un uygulamayı tanıması buna bağlıdır. Değiştireceksen ilk sürümden önce `app/scripts/package.sh` içinde değiştir.
