# RAM Brief

RAM Brief is a native macOS utility for reading memory pressure and finding the apps, projects, and simulator sessions that use your RAM. The app’s interface is in Turkish.

RAM Brief, Mac’in bellek baskısını ve açık geliştirici işlerini tek pencerede gösterir. Seçtiğiniz uygulamaları ve doğrulanmış simülatör oturumlarını kapatabilir, uygun Python süreçlerini durdurabilirsiniz.

## Ekran görüntüleri

Görseller, uygulamanın SwiftUI arayüzünden kontrollü örnek verilerle alındı.

![RAM Brief ana ekranı, bellek baskısı ve iş grupları](docs/screenshots/overview-light.webp)

| Koyu tema | Kapatma onayı |
| --- | --- |
| [![RAM Brief koyu tema](docs/screenshots/overview-dark.webp)](docs/screenshots/overview-dark.webp) | [![RAM Brief kapatma onayı](docs/screenshots/close-review.webp)](docs/screenshots/close-review.webp) |

## Kaynaktan derleme

macOS 15 veya üstü ve Swift 6 içeren Xcode araç zinciri gerekir. Kaynak, Apple Silicon üzerinde doğrulandı.

```sh
./Scripts/build-app.sh
swift test
```

Betik, bu Mac için yerel olarak imzalı `Dist/RAM Brief.app` paketini oluşturur. Kontrollü örnek ekranı `swift run RAMBrief --validation-preview` ile açılır. Açık tema için `--validation-light` ekleyebilirsiniz.

## Kullanım

1. Finder’da `Dist/RAM Brief.app` dosyasını açın. Üst panelde güncel bellek baskısı ile kullanılan ve fiziksel RAM’i birlikte okuyun. Örnekler biriktikçe zaman çizgisi görünür. Sıkıştırılmış bellek, swap, toplam CPU ve son ölçüm saati panelin altındaki ölçüm satırında yer alır.
2. İş listesini RAM’e, CPU’ya veya yakın dönem RAM artışına göre sıralayın. **⌘F** ile ad, bilinen proje, alt iş veya PID arayın. Okuduğunuz satır sabitlenirken sıralama değişirse **Sırayı güncelle** görünür. Bir grubu açarak alt süreçleri, ölçüm kapsamını ve önerinin dayanağını görün.
3. Belirli bir proje için **Proje klasörleri** menüsünden klasör ekleyebilirsiniz. Seçilen klasörler yerel uygulama tercihlerinde saklanır.

Sistem RAM kullanımı macOS sayaçlarından hesaplanan bir tahmindir. Grup RAM’i ölçülebilen fiziksel bellek ayak izlerini toplar. Liste ölçüm kapsamını gösterir ve eski bir liste kullanılıyorsa son geçerli ölçüm zamanını belirtir. Grup RAM farkında aynı süreçlerin büyümesi ile süreçlerin eklenip çıkması ayırt edilir. Süreç CPU’sunda %100 bir mantıksal çekirdeğin tam kullanımına, **Toplam CPU** göstergesinde %100 tüm mantıksal çekirdeklerin tam kullanımına karşılık gelir.

Pencere görünürken ölçümler yaklaşık üç saniyede bir yenilenir. Baskı grafiği en fazla son beş dakikayı, RAM farkı ve swap hareketi en fazla son bir dakikayı kapsar. Uyku ve örnekleme kesintisi fark hesaplarını sıfırlar. Pencereye dönünce yeni veri alınana kadar son okuma ayrıca belirtilir.

## Seçerek kapatma

1. İş grubu satırındaki seçim kutusunu kullanın. **Tümünü Seç**, önceki seçimin yerine arama ve süzgeçteki bütün uygun uygulamaları, simülatörleri ve Python süreçlerini işaretler.
2. **Seçimi gözden geçir** ile gerçek hedef adını, PID veya cihaz kimliğini ve ilgili iş uyarısını okuyun. Filtre dışında kalan seçimler ayrıca işaretlenir ve onaydan çıkarılabilir. Örneğin Codex işleri ChatGPT uygulamasında çalışıyorsa kapatma hedefi ekranda **ChatGPT** olarak görünür.
3. Onaydan sonra her hedefin sonucu ayrı görünür. Hedefin kimliği ve iş durumu, sırası geldiğinde yeniden ölçülür. Uygulamalara normal macOS kapatma isteği gönderilir ve varsa kendi kayıt pencereleri açılabilir. Simülatör kapatma isteği doğrulanan tek cihaz oturumuna gider.
4. İşlem sonuçlarında bekleyen hedeflerin durumu güncellenir. Uygun hedefler yeniden seçilip onaylanabilir. Yeterli ölçüm varsa önceki ve sonraki sistem RAM’i ile bellek baskısı görünür. Bu fark ölçüm aralığındaki bütün sistem değişimlerini içerir.

Python satırında PID ve doğrulanabilen sahiplik görünür. Python süreçlerini satır kutularıyla işaretleyebilir veya arama ve süzgeçteki sonuçları **Tümünü Seç** ile seçebilirsiniz. Onayda belirtilen PID’ye durdurma isteği (SIGTERM) gönderilir. Bir Codex MCP süreci durursa bağlı araç veya devam eden çağrı kesilebilir.

Sistem servisleri, diğer bağımsız süreçler ve ortak simülatör arayüzü gözlem kapsamındadır. Hedefin oturumu veya iş durumu değişirse yeniden seçim ve onay gerekebilir.

## Önerileri okuma

- **Açık bırak** doğrulanabilen test, derleme veya dışa aktarım gibi etkin bir işe dayanır.
- **Bekle** yeni başlayan işin ölçümlerinin kararlı hâle gelmesini bekler.
- **Belirsiz** hangi hedefin veya etkinlik kanıtının eksik olduğunu belirtir.
- **Kapatmayı düşünebilirsin** yüksek veya kritik bellek baskısı altında, en az bir saattir açık ve iki dakika kesintisiz gözlem boyunca etkin iş belirtisi bulunmayan uygun simülatörler için gösterilir.
- **Müdahale gerekmiyor** normal bellek baskısında uygulamanın gözlemiyle bir işlem gerekmediğini belirtir.

## Lisans

Kaynak kodu [MIT lisansıyla](LICENSE) paylaşılır.
