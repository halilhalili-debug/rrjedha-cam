# Rrjedha Cam

Aplikacion iPhone (SwiftUI) për transmetim të drejtpërdrejtë video + audio nga kamera e telefonit
drejt çdo serveri **RTMP / RTMPS** (YouTube, Facebook, Twitch, ose serveri juaj), me
**adaptive bitrate** që përshtatet me rrjetin.

Kodi është origjinal dhe i shkruar nga e para: klienti RTMP, paketimi FLV/AMF0, enkodimi me
VideoToolbox dhe ndërfaqja. Nuk përdoret asnjë librari e jashtme, as emra, pamje apo materiale
nga aplikacione të tjera.

> **E rëndësishme:** projekti u shkrua në Windows, ku nuk ka Xcode, prandaj **nuk është kompiluar ende**.
> Kodi është kontrolluar me kujdes, por ndërtimi i parë në Mac mund të nxjerrë ndonjë gabim të vogël.
> Nëse ndodh, kopjoni mesazhin e gabimit nga Xcode (skedari dhe rreshti) dhe dërgojeni për rregullim.

---

## Çfarë bën

| Fusha | Detaje |
|---|---|
| Kamera | E pasme / e përparme, zoom me dy gishta dhe butona zoom-i (0.5×, 1×, 2×… sipas lenteve të telefonit), prekje për fokus dhe ekspozim, kyçje AE/AF, kompensim ekspozimi (EV), dritë (torch), pamje live |
| Audio | Mikrofoni me matës niveli, buton heshtjeje (mute) |
| Video | H.264 me hardware (VideoToolbox); HEVC/H.265 opsional (Enhanced RTMP) |
| Audio | AAC-LC 64–160 kbps |
| Protokolli | RTMP dhe RTMPS (TLS), klient i shkruar vetë mbi Network.framework |
| Destinacionet | Profile të ruajtura (YouTube, YouTube RTMPS, Facebook, Twitch, server personal); çelësat ruhen në **Keychain**; buton "Testo lidhjen" |
| Adaptive bitrate | Ul dhe ngre bitrate-in sipas buffer-it të dërgimit, RTT-së dhe paketave në pritje, brenda kufijve min/maks; opsionalisht ul fps-në dhe rezolucionin |
| Cilësimet | 720p / 1080p, 25 / 30 / 60 fps, bitrate fillestar / min / maks, intervali i keyframe-ve, orientimi, stabilizimi, pasqyrimi i kamerës së përparme |
| Statistikat në ekran | Bitrate-i dalës, bitrate-i i synuar, fps (dalje / synim / kamera), rezolucioni, RTT, buffer-i, kuadro të humbura, kohëzgjatja, gjendja e lidhjes, rilidhjet, grafik i bitrate-it |
| Rilidhja | Automatike pas shkëputjes, me vonesë që rritet gradualisht (deri 30 s) dhe menjëherë kur rrjeti kthehet |
| Regjistrimi lokal | Opsional, gjatë transmetimit ose më vete, në cilësi të plotë (.mov); ndarje, ruajtje në Foto, i dukshëm te aplikacioni Files |

---

## Kërkesat

- **Mac** me **Xcode 16 ose më të ri** (Xcode 16 kërkon macOS 14.5 Sonoma ose më të ri).
  Pa Mac: GitHub e ndërton `.ipa`-n dhe e instaloni nga Windows me Sideloadly, shih
  [Pa Mac: .ipa nga GitHub + Sideloadly](#pa-mac-ipa-nga-github--sideloadly).
- **iPhone** me **iOS 16 ose më të ri**. Duhet telefon i vërtetë: simulatori nuk ka kamerë.
- **Apple ID**:
  - falas: mjafton për ta instaluar në telefonin tuaj, por aplikacioni skadon pas **7 ditësh** (e instaloni sërish nga Xcode) dhe lejohen deri 3 aplikacione njëkohësisht;
  - Apple Developer Program (me pagesë): instalim për 1 vit, TestFlight dhe App Store.
- Kabllo USB (ose lidhje me Wi-Fi pasi telefoni të jetë çiftuar një herë me Xcode).

---

## Struktura e projektit

```
rrjedha-cam/
├── RrjedhaCam.xcodeproj          Projekti Xcode (hapni këtë)
├── Config/Info.plist             Lejet (kamera, mikrofoni, rrjeti lokal, Foto), orientimet
├── RrjedhaCam/
│   ├── App/                      Hyrja e aplikacionit, AppModel (gjendja për ndërfaqen)
│   ├── Capture/                  AVCaptureSession: kamera, zoom, fokus, dritë, mikrofoni
│   ├── Encoding/                 VideoToolbox H.264/HEVC dhe AAC (AVAudioConverter)
│   ├── RTMP/                     Klienti RTMP/RTMPS, chunk-et, AMF0, FLV, URL-të
│   ├── Streaming/                StreamEngine (lidhja, rilidhja, statistikat), adaptive bitrate, regjistrimi lokal
│   ├── Model/                    Cilësimet dhe profilet (Keychain)
│   ├── UI/                       Ekranet SwiftUI
│   └── Assets.xcassets           Ikona dhe ngjyrat
├── RrjedhaCamTests/              Teste njësi (RTMP, AMF0, FLV, URL, ABR)
├── tools/make_icon.py            Gjeneruesi i ikonës (Python, pa librari shtesë)
├── project.yml                   Rezervë për XcodeGen (vetëm nëse projekti nuk hapet)
└── .github/workflows/ios-build.yml   Ndërtim automatik në GitHub: RrjedhaCam.ipa + testet
```

---

## Si ndërtohet

1. **Kaloni dosjen `rrjedha-cam` në Mac** (USB, OneDrive/iCloud, ose një repository GitHub).
2. Hapni **`RrjedhaCam.xcodeproj`** me Xcode.
3. Shtoni Apple ID-në te Xcode nëse s'e keni shtuar: **Xcode → Settings → Accounts → +**.
4. Në listën majtas zgjidhni projektin **RrjedhaCam** → target-in **RrjedhaCam** → skedën
   **Signing & Capabilities**:
   - lini të aktivizuar **Automatically manage signing**;
   - te **Team** zgjidhni Apple ID-në tuaj (p.sh. "Emri Mbiemri (Personal Team)");
   - nëse Xcode thotë se **Bundle Identifier** `al.rrjedha.cam` nuk është i lirë, ndryshojeni në diçka
     unike, p.sh. `al.rrjedha.cam.emri`.
5. Lidhni iPhone-in me kabllo dhe zgjidheni lart në shiritin e Xcode si destinacion.
6. Shtypni **▶ Run** (⌘R).

Nëse projekti nuk hapet në versionin tuaj të Xcode, rindërtojeni me XcodeGen:

```bash
brew install xcodegen
cd rrjedha-cam
xcodegen generate
```

---

## Si instalohet në iPhone (herën e parë)

1. Kur lidhni telefonin, në iPhone zgjidhni **Trust / Beso këtë kompjuter**.
2. Aktivizoni **Developer Mode** (iOS 16+): **Settings → Privacy & Security → Developer Mode → On**.
   Telefoni rindizet dhe pyet sërish; zgjidhni **Turn On**.
   (Opsioni shfaqet pasi telefoni të jetë lidhur të paktën një herë me Xcode.)
3. Shtypni ▶ te Xcode. Me Apple ID falas, herën e parë iPhone thotë **"Untrusted Developer"**:
   **Settings → General → VPN & Device Management →** Apple ID-ja juaj **→ Trust**. Pastaj hapeni sërish.
4. Kur hapet aplikacioni, lejoni:
   - **Kamerën** dhe **Mikrofonin**;
   - **Rrjetin lokal (Local Network)**: del kur lidheni herën e parë me një server në Wi-Fi-n tuaj.
     Pa këtë leje, lidhja me kompjuterin në shtëpi/zyrë nuk funksionon.

---

## Pa Mac: .ipa nga GitHub + Sideloadly

Çdo herë që kodi ngarkohet në GitHub, workflow-i `.github/workflows/ios-build.yml` e ndërton
aplikacionin në një makinë macOS dhe krijon **`RrjedhaCam.ipa`** (pa nënshkrim).
Nënshkrimin me Apple ID-në tuaj e bën Sideloadly në Windows.

1. **Shkarkimi i `.ipa`**: lidhja e drejtpërdrejtë, pa ZIP dhe pa hyrje në GitHub, tregon gjithmonë
   ndërtimin e fundit:
   <https://github.com/halilhalili-debug/rrjedha-cam/releases/latest/download/RrjedhaCam.ipa>
   (të gjitha versionet: **Releases** te faqja e repo-s). Rezervë: **Actions** → ndërtimi i fundit
   **iOS build** → **Artifacts** → **RrjedhaCam-ipa** (ZIP, ruhet 30 ditë). Për ndërtim të ri pa
   ndryshuar kodin: **Actions → iOS build → Run workflow**.
2. **Sideloadly** në Windows: shkarkojeni nga faqja zyrtare `sideloadly.io` dhe ndiqni udhëzimet e tij
   për iTunes/iCloud (duhen për lidhjen me iPhone-in).
3. Lidhni iPhone-in me kabllo dhe zgjidhni **Trust / Beso** në telefon.
4. Tërhiqni `RrjedhaCam.ipa` në Sideloadly, shkruani Apple ID-në dhe shtypni **Start**.
   Sideloadly kërkon fjalëkalimin e Apple ID-së (e dërgon te Apple për nënshkrimin). Nëse nuk dëshironi
   ta jepni atë kryesor, përdorni një Apple ID të veçantë.
5. Në iPhone:
   - **Settings → Privacy & Security → Developer Mode → On** (telefoni rindizet);
   - **Settings → General → VPN & Device Management →** Apple ID-ja juaj **→ Trust**.
6. Hapni **Rrjedha Cam** dhe lejoni kamerën, mikrofonin dhe rrjetin lokal.

Me Apple ID falas aplikacioni punon **7 ditë**; pastaj e instaloni sërish me Sideloadly (të dhënat dhe
profilet mbeten nëse nuk e fshini aplikacionin). Alternativë e Sideloadly: **AltStore** (`altstore.io`).

### Direkt në telefon (SideStore / AltStore)

Apple nuk lejon që një `.ipa` e shkarkuar me Safari të instalohet vetvetiu. Me **SideStore**
(`sidestore.io`) ose **AltStore** (`altstore.io`) instalimi bëhet nga vetë telefoni:

1. **Një herë, me kompjuter:** instaloni SideStore ose AltStore në iPhone sipas udhëzimeve në faqen e tyre
   zyrtare. Pastaj aktivizoni **Developer Mode** dhe **Trust**, si në hapin 5 më sipër.
2. Në iPhone hapni me Safari lidhjen
   <https://github.com/halilhalili-debug/rrjedha-cam/releases/latest/download/RrjedhaCam.ipa>
   → **Download**. Skedari ruhet te **Files → Downloads**.
3. Hapni SideStore/AltStore → **My Apps** → **+** → zgjidhni `RrjedhaCam.ipa`. Aplikacioni instalohet.
4. Për version të ri përsërisni hapat 2–3. Nënshkrimi falas zgjat 7 ditë: SideStore e rinovon në vetë
   telefonin (**Refresh**), AltStore kërkon që AltServer në kompjuter të jetë ndezur në të njëjtin Wi-Fi.

Për instalim pa asnjë kompjuter dhe pa afat 7-ditor duhet **Apple Developer Program** (me pagesë) dhe
**TestFlight**.

---

## Si përdoret

1. **Destinacioni:** prekni butonin lart djathtas (ose Cilësimet → Destinacioni) → **+** →
   zgjidhni platformën, vendosni URL-në dhe **stream key**-n → **Testo lidhjen** → **Ruaj**.
   Mund të ruani disa destinacione dhe të zgjidhni cilin të përdorni.
2. **Cilësimet** (ikona ⚙︎): rezolucioni, fps-ja, kodeku, bitrate-i, keyframe-t, orientimi,
   stabilizimi, adaptive bitrate, audio, rilidhja, regjistrimi.
3. **Nisja:** butoni i madh i rrumbullakët. Gjatë transmetimit shihni **LIVE**, kohëzgjatjen dhe statistikat.
   I njëjti buton e ndal transmetimin.
4. **Kamera:** dy gishta për zoom ose butonat e zoom-it; prekje mbi pamje për fokus; 🔒 për kyçjen
   AE/AF; ± për ekspozimin; dritë; ndërrim kamere; heshtje e mikrofonit.
5. **Regjistrimi lokal:** butoni i vogël i kuq. Regjistrimet gjenden te Cilësimet → Regjistrimet
   dhe te aplikacioni **Files → On My iPhone → Rrjedha Cam → Recordings**.

Orientimi i transmetimit zgjidhet te Cilësimet (horizontal ose vertikal); ndërfaqja rrotullohet sipas tij.

---

## Testimi me server RTMP lokal në Windows

Telefoni dhe kompjuteri duhet të jenë në **të njëjtin rrjet Wi-Fi**.

### 1. Gjeni IP-në e kompjuterit

```powershell
ipconfig
```

Merrni **IPv4 Address** te përshtatësi Wi-Fi (p.sh. `192.168.1.10`). Rrjeti Wi-Fi në Windows duhet të
jetë **Private** (Settings → Network & internet → Wi-Fi → rrjeti juaj → Network profile type → Private).

### 2. Opsioni A (i rekomanduar): MediaMTX

[MediaMTX](https://github.com/bluenviron/mediamtx) është server falas që pranon RTMP dhe e shpërndan
streamin si RTMP, RTSP, HLS dhe WebRTC.

1. Shkarkoni `mediamtx_vX.Y.Z_windows_amd64.zip` nga faqja **Releases** e projektit dhe nxirreni,
   p.sh. në `C:\mediamtx`.
2. Nisni serverin:

   ```powershell
   cd C:\mediamtx
   .\mediamtx.exe
   ```

   Kur Windows pyet për Firewall-in, lejojeni në **Private networks**. Ose hapni portën vetë
   (PowerShell si Administrator):

   ```powershell
   New-NetFirewallRule -DisplayName "RTMP 1935" -Direction Inbound -Protocol TCP -LocalPort 1935 -Action Allow -Profile Private
   ```

3. Në Rrjedha Cam krijoni destinacionin:
   - Platforma: **Server personal**
   - URL: `rtmp://192.168.1.10:1935/live` (me IP-në tuaj)
   - Stream key: `test`
4. Prekni **Testo lidhjen**, pastaj nisni transmetimin. Në dritaren e MediaMTX duhet të shfaqet diçka si
   `is publishing to path 'live/test'`.
5. Shikoni streamin në kompjuter:
   - **VLC** → Media → Open Network Stream → `rtmp://localhost:1935/live/test`
     (ose `rtsp://localhost:8554/live/test`, me vonesë më të vogël);
   - shfletuesi: `http://localhost:8888/live/test` (HLS) ose `http://localhost:8889/live/test` (WebRTC);
   - ose `ffplay rtmp://localhost:1935/live/test`.

Për **HEVC** përdorni një version të ri të MediaMTX dhe shikojeni me RTSP ose WebRTC. Testoni fillimisht me **H.264**.

### 3. Opsioni B: vetëm FFmpeg (ffplay si marrës)

Me [FFmpeg për Windows](https://www.gyan.dev/ffmpeg/builds/), `ffplay` mund ta marrë streamin drejtpërdrejt:

```powershell
ffplay -f flv -listen 1 -i rtmp://0.0.0.0:1935/live/test
```

Në aplikacion përdorni URL `rtmp://192.168.1.10:1935/live` dhe çelës `test`. `ffplay` pranon vetëm një
transmetim dhe mbyllet kur ai ndalet, prandaj nisni komandën sërish për çdo provë.

### 4. Lidhja me Rrjedha Live

Rrjedha Live merr (pull) hyrjet vetë, prandaj MediaMTX shërben si urë: telefoni dërgon te MediaMTX,
ndërsa te Rrjedha Live shtoni si hyrje `rtmp://localhost:1935/live/test` (ose
`rtsp://localhost:8554/live/test`) nëse Rrjedha Live punon në të njëjtin kompjuter. Nga një kompjuter
tjetër përdorni IP-në e kompjuterit ku punon MediaMTX në vend të `localhost`.

### 5. Testimi i adaptive bitrate dhe i rilidhjes

- Në iPhone: **Settings → Developer → Network Link Conditioner** → aktivizoni p.sh. profilin
  **3G** ose krijoni një profil me ngarkim (uplink) 1–2 Mbps. Gjatë transmetimit do të shihni te
  statistikat **Buffer**-in të rritet, **Synimi** të bjerë dhe, pas fikjes së kufizimit, bitrate-in të
  ngrihet gradualisht.
- Rilidhja: ndalni dhe nisni sërish MediaMTX, ose fikni Wi-Fi-n për pak sekonda. Gjendja kalon në
  **Rilidhje (n)…** dhe kthehet në **LIVE** kur serveri/rrjeti kthehet.

---

## Platformat dhe cilësimet e rekomanduara

| Platforma | URL | Kodeku | Rekomandim |
|---|---|---|---|
| YouTube | `rtmp://a.rtmp.youtube.com/live2` ose `rtmps://a.rtmps.youtube.com:443/live2` | H.264 (HEVC mbështetet) | 1080p30: 3000–6000 kbps; keyframe 2 s |
| Facebook | `rtmps://live-api-s.facebook.com:443/rtmp/` (vetëm RTMPS) | H.264 | 720p–1080p30, deri ~6000 kbps; keyframe 2 s |
| Twitch | `rtmp://live.twitch.tv/app` | H.264 | deri 6000 kbps; keyframe 2 s |
| Server personal | `rtmp://IP:1935/app` | H.264 / HEVC | sipas serverit |

Çelësi i stream-it merret nga paneli i secilës platformë: YouTube Studio, Facebook Live Producer,
Twitch Creator Dashboard. Mos e ndani me askënd.

---

## Si funksionon adaptive bitrate

Çdo sekondë aplikacioni mat:

- **buffer-in e dërgimit**: të dhëna në radhë + të dërguara por ende pa konfirmim nga serveri
  (mesazhet *Acknowledgement* të RTMP), të shprehura në sekonda video;
- **ritmin e matur të dërgimit**;
- **RTT**-në e lidhjes TCP (nga Network.framework).

Rregullat (AIMD: ulje e shpejtë, ngritje e kujdesshme):

- buffer > 2 s → bitrate × 0.6 (jo mbi 80% të ritmit të matur);
- buffer > 1 s, buffer në rritje mbi 0.5 s, ose RTT shumë më e lartë se minimumi → bitrate × 0.8;
- rrjet i qetë (buffer < 0.25 s) → +7% (së paku +100 kbps) çdo disa sekonda;
- nëse një ngritje shkakton menjëherë mbingarkesë, pritet dy herë më gjatë para ngritjes tjetër (deri 60 s);
- bitrate-i qëndron gjithmonë brenda kufijve **min/maks** të cilësimeve.

Kur bitrate-i bie shumë nën nevojën e rezolucionit/fps-së aktuale (nëse lejohet te Cilësimet), ulet
fillimisht **fps-ja** (60 → 30 → 15) dhe pastaj **rezolucioni** (1080 → 720 → 540 → 360), me të paktën
8 s ndërmjet ndryshimeve. Kur rrjeti përmirësohet, ngjitet përsëri një shkallë në herë.

Nëse rrjeti bie aq sa radha kalon 2.5 s, video në pritje hidhet dhe transmetimi vazhdon nga një
keyframe i ri. Kështu vonesa nuk grumbullohet pa fund dhe audio mbetet e vazhdueshme.

---

## Testet njësi

Te Xcode: **Product → Test** (⌘U). Testet mbulojnë AMF0, chunk-et RTMP, paketimin FLV, leximin e
URL-ve, kontrolluesin e bitrate-it dhe shkallët e cilësisë.

Nga terminali i Mac-ut:

```bash
xcodebuild -project RrjedhaCam.xcodeproj -scheme RrjedhaCam \
  -destination 'platform=iOS Simulator,name=iPhone 16' test
```

Nëse projekti vendoset në GitHub (me dosjen `rrjedha-cam` si rrënjë), workflow-i
`.github/workflows/ios-build.yml` e kompilon automatikisht në një makinë macOS, krijon `RrjedhaCam.ipa`
dhe ekzekuton testet. Kjo është mënyrë e mirë për ta kontrolluar kompilimin edhe pa Mac.

---

## Ikona

Ikona (lente kamere me valë që "rrjedhin" dhe pikë e kuqe "live") gjenerohet nga
`tools/make_icon.py`. Për ta ndryshuar, ndryshoni ngjyrat në skript dhe ekzekutoni:

```powershell
python tools/make_icon.py
```

---

## Kufizime të njohura

- iOS nuk e lejon kamerën në sfond: nëse dilni nga aplikacioni ose bllokoni ekranin, video ndalet.
  Lidhja mbetet; pas kthimit vazhdon, ose rilidhet. Ekrani nuk fiket vetë gjatë transmetimit.
- Simulatori nuk ka kamerë: aplikacioni duhet provuar në iPhone.
- HEVC kërkon server që mbështet **Enhanced RTMP**. Për Twitch dhe Facebook përdorni H.264.
- Regjistrimi lokal ruhet me rezolucionin e plotë të kamerës. Nuk ndikohet nga uljet e adaptive bitrate.
- Orientimi zgjidhet para nisjes. Gjatë transmetimit nuk ndryshon, edhe nëse rrotulloni telefonin.

---

## Zgjidhja e problemeve

| Mesazhi / problemi | Shkaku i mundshëm dhe zgjidhja |
|---|---|
| *lidhja u refuzua* | Serveri nuk po punon ose porta është e gabuar. Nisni MediaMTX dhe kontrolloni `:1935`. |
| *serveri nuk arrihet nga ky rrjet* / *Serveri nuk u përgjigj në kohë* | IP e gabuar, Firewall-i i Windows, telefoni në rrjet tjetër (ose në të dhëna celulare), ose leja **Local Network** e fikur: Settings → Privacy & Security → Local Network → Rrjedha Cam. |
| *Handshake RTMP dështoi* | Në atë adresë/portë nuk ka server RTMP, ose përdorni `rtmp://` aty ku duhet `rtmps://` (ose anasjelltas). |
| *Serveri e refuzoi transmetimin* | Stream key ose emri i aplikacionit (`/live`, `/live2`, `/app`) është i gabuar, ose transmetimi në platformë nuk është gati. |
| Ekran i zi në platformë, ndërsa aplikacioni tregon LIVE | Provoni H.264 në vend të HEVC dhe keyframe 2 s. |
| Xcode: *Signing for "RrjedhaCam" requires a development team* | Zgjidhni Team te Signing & Capabilities. |
| Xcode: *Failed to register bundle identifier* | Ndryshoni Bundle Identifier në diçka unike. |
| iPhone: *Untrusted Developer* | Settings → General → VPN & Device Management → Trust. |
| Aplikacioni nuk hapet pas një jave | Me Apple ID falas, instalimi skadon pas 7 ditësh. Shtypni ▶ sërish te Xcode. |
