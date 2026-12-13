# RAM Brief

[English](#english) · [Türkçe](#türkçe)

## English

RAM Brief is a native macOS utility for reading memory pressure and finding the apps, projects, and simulator sessions that use your RAM. You can review and quit selected apps, shut down verified simulator sessions, or stop eligible Python processes. The interface is available in English and Turkish.

### Screenshots

The screenshots show the native SwiftUI interface with controlled sample data.

![RAM Brief dashboard in English showing memory pressure and work groups](docs/screenshots/overview-en.webp)

[![RAM Brief confirmation for selected processes and apps in English](docs/screenshots/close-review-en.webp)](docs/screenshots/close-review-en.webp)

### Build from source

Requires macOS 15 or later and an Xcode toolchain with Swift 6. Verified on Apple Silicon.

```sh
./Scripts/build-app.sh
swift test
```

The script creates a locally signed app at `Dist/RAM Brief.app`. Run `swift run RAMBrief --validation-preview` to open the controlled preview. Add `--validation-light` to preview the light appearance.

### Usage

RAM Brief opens in Turkish if your primary language is Turkish and in English otherwise. The **Language** menu remembers your choice.

1. Open `Dist/RAM Brief.app` in Finder. The top panel shows current memory pressure, estimated RAM use, physical RAM, compressed memory, swap, total CPU, and the last sample time. The pressure chart appears after the app collects enough samples.
2. Sort work groups by RAM, CPU, or recent RAM growth. Press **⌘F** to find a group, verified project, subtask, or PID. If the order changes while you are reading a row, **Refresh order** applies the new ranking. Expand a group to see its processes, measurement coverage, and the evidence behind the recommendation.
3. Use **Project folders** to add a folder for matching processes to a project. RAM Brief stores your folder choices on this Mac.

System RAM use is estimated from macOS counters. Group RAM adds the physical footprints of processes that could be measured. The list shows its measurement coverage and the last successful sample time when it has to reuse older data. RAM trends distinguish growth in the same processes from processes joining or leaving a group. For process CPU, 100% means one logical core is fully used. For **Total CPU**, 100% means all logical cores are fully used.

While the window is visible, sampling runs about every three seconds. The pressure chart covers up to five minutes. RAM changes and swap activity cover up to one minute. Sleep or gaps in sampling reset the change calculations. When you return to the window, the app labels the last reading until a fresh one arrives.

### Select and close targets

1. Use the checkbox on a work group. **Select all** replaces your previous selection with all eligible apps, simulators, and Python processes in the current search and filter.
2. Open **Review selection** to see the actual target, its PID or device ID, and any warning about active work. Remove any target before confirming. Missing targets are excluded and hidden selections are marked. If Codex jobs are hosted by ChatGPT, the actual target appears as **ChatGPT**.
3. After confirmation, results appear per target. RAM Brief rechecks identity and activity before acting. Apps receive a standard macOS quit request and can show their own save dialogs. A simulator shutdown request goes to the single verified device session.
4. Open **History** for pending actions and the last ten completed batches. If a simulator command stalls, **Check status** reads its process state without sending another request. Eligible targets can be selected and reviewed again. When enough samples are available, the outcome shows before-and-after values for system RAM and memory pressure. The difference includes all system changes during the measurement window.

Python rows show the PID and any verified ownership. You can select them individually or use **Select all** with a search or filter. Confirmation sends a termination request (SIGTERM) to the listed PID. Stopping a Codex MCP process may interrupt its tool or a call in progress.

System services, other standalone processes, and the shared Simulator interface are available for inspection. If a target’s session or activity changes, you may need to select and confirm it again.

### Read recommendations

- **Keep open** identifies verified activity such as a test, build, or export.
- **Wait** gives a newly started job time to settle.
- **Uncertain** identifies a target or evidence the app could not verify.
- **Consider closing** appears under elevated or critical memory pressure for eligible simulators that have been open for at least an hour, with no sign of active work during two minutes of uninterrupted monitoring.
- **No action needed** indicates normal memory pressure and no need to intervene based on the current observations.

### License

The source code is available under the [MIT License](LICENSE).

## Türkçe

RAM Brief, Mac’in bellek baskısını ve açık geliştirici işlerini tek pencerede gösterir. Seçtiğiniz uygulamaları ve doğrulanmış simülatör oturumlarını kapatabilir, uygun Python süreçlerini durdurabilirsiniz.

### Ekran görüntüleri

Görseller, uygulamanın SwiftUI arayüzünden kontrollü örnek verilerle alındı.

![RAM Brief ana ekranı, bellek baskısı ve iş grupları](docs/screenshots/overview-light.webp)

| Koyu tema | Kapatma onayı |
| --- | --- |
| [![RAM Brief koyu tema](docs/screenshots/overview-dark.webp)](docs/screenshots/overview-dark.webp) | [![RAM Brief kapatma onayı](docs/screenshots/close-review.webp)](docs/screenshots/close-review.webp) |

### Kaynaktan derleme

macOS 15 veya üstü ve Swift 6 içeren Xcode araç zinciri gerekir. Kaynak, Apple Silicon üzerinde doğrulandı.

```sh
./Scripts/build-app.sh
swift test
```

Betik, bu Mac için yerel olarak imzalı `Dist/RAM Brief.app` paketini oluşturur. Kontrollü örnek ekranı `swift run RAMBrief --validation-preview` ile açılır. Açık tema için `--validation-light` ekleyebilirsiniz.

### Kullanım

İlk açılışta birincil sistem dili Türkçeyse Türkçe, diğer durumlarda İngilizce kullanılır. **Dil** menüsünden değiştirebilirsiniz. RAM Brief seçiminizi sonraki açılışlarda hatırlar.

1. Finder’da `Dist/RAM Brief.app` dosyasını açın. Üst panelde güncel bellek baskısı ile kullanılan ve fiziksel RAM’i birlikte okuyun. Örnekler biriktikçe zaman çizgisi görünür. Sıkıştırılmış bellek, swap, toplam CPU ve son ölçüm saati panelin altındaki ölçüm satırında yer alır.
2. İş listesini RAM’e, CPU’ya veya yakın dönem RAM artışına göre sıralayın. **⌘F** ile ad, bilinen proje, alt iş veya PID arayın. Okuduğunuz satır sabitlenirken sıralama değişirse **Sırayı güncelle** görünür. Bir grubu açarak alt süreçleri, ölçüm kapsamını ve önerinin dayanağını görün.
3. Belirli bir proje için **Proje klasörleri** menüsünden klasör ekleyebilirsiniz. Seçilen klasörler yerel uygulama tercihlerinde saklanır.

Sistem RAM kullanımı macOS sayaçlarından hesaplanan bir tahmindir. Grup RAM’i ölçülebilen fiziksel bellek ayak izlerini toplar. Liste ölçüm kapsamını gösterir ve eski bir liste kullanılıyorsa son geçerli ölçüm zamanını belirtir. Grup RAM farkında aynı süreçlerin büyümesi ile süreçlerin eklenip çıkması ayırt edilir. Süreç CPU’sunda %100 bir mantıksal çekirdeğin tam kullanımına, **Toplam CPU** göstergesinde %100 tüm mantıksal çekirdeklerin tam kullanımına karşılık gelir.

Pencere görünürken ölçümler yaklaşık üç saniyede bir yenilenir. Baskı grafiği en fazla son beş dakikayı, RAM farkı ve swap hareketi en fazla son bir dakikayı kapsar. Uyku ve örnekleme kesintisi fark hesaplarını sıfırlar. Pencereye dönünce yeni veri alınana kadar son okuma ayrıca belirtilir.

### Seçerek kapatma

1. İş grubu satırındaki seçim kutusunu kullanın. **Tümünü Seç**, önceki seçimin yerine arama ve süzgeçteki bütün uygun uygulamaları, simülatörleri ve Python süreçlerini işaretler.
2. **Seçimi gözden geçir** ile gerçek hedef adını, PID veya cihaz kimliğini ve ilgili iş uyarısını okuyun. Her hedefi onaydan çıkarabilirsiniz. Kaybolan hedefler işlemden çıkarılır, filtre dışında kalanlar işaretlenir. Örneğin Codex işleri ChatGPT uygulamasında çalışıyorsa kapatma hedefi ekranda **ChatGPT** olarak görünür.
3. Onaydan sonra her hedefin sonucu ayrı görünür. Hedefin kimliği ve iş durumu, sırası geldiğinde yeniden ölçülür. Uygulamalara normal macOS kapatma isteği gönderilir ve varsa kendi kayıt pencereleri açılabilir. Simülatör kapatma isteği doğrulanan tek cihaz oturumuna gider.
4. **İşlem geçmişi** bekleyen işlemleri ve tamamlanan son on grubu gösterir. Simülatör komutu takılırsa **Durumu kontrol et** yeni istek göndermeden cihaz sürecini kontrol eder. Uygun hedefler yeniden seçilip onaylanabilir. Yeterli ölçüm varsa önceki ve sonraki sistem RAM’i ile bellek baskısı görünür. Bu fark ölçüm aralığındaki bütün sistem değişimlerini içerir.

Python satırında PID ve doğrulanabilen sahiplik görünür. Python süreçlerini satır kutularıyla işaretleyebilir veya arama ve süzgeçteki sonuçları **Tümünü Seç** ile seçebilirsiniz. Onayda belirtilen PID’ye durdurma isteği (SIGTERM) gönderilir. Bir Codex MCP süreci durursa bağlı araç veya devam eden çağrı kesilebilir.

Sistem servisleri, diğer bağımsız süreçler ve ortak simülatör arayüzü gözlem kapsamındadır. Hedefin oturumu veya iş durumu değişirse yeniden seçim ve onay gerekebilir.

### Önerileri okuma

- **Açık bırak** doğrulanabilen test, derleme veya dışa aktarım gibi etkin bir işe dayanır.
- **Bekle** yeni başlayan işin ölçümlerinin kararlı hâle gelmesini bekler.
- **Belirsiz** hangi hedefin veya etkinlik kanıtının eksik olduğunu belirtir.
- **Kapatmayı düşünebilirsin** yüksek veya kritik bellek baskısı altında, en az bir saattir açık ve iki dakika kesintisiz gözlem boyunca etkin iş belirtisi bulunmayan uygun simülatörler için gösterilir.
- **Müdahale gerekmiyor** normal bellek baskısında uygulamanın gözlemiyle bir işlem gerekmediğini belirtir.

### Lisans

Kaynak kodu [MIT lisansıyla](LICENSE) paylaşılır.
