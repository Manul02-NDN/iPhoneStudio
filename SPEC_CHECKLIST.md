# Specification Compliance & QA Verification Checklist (`SPEC_CHECKLIST.md`)

> Every single item below must be `[x]` implemented without stubs/placeholders and verified by automated harsh/realistic tests before final sign-off. **LANVid** (`LVSP v1` via `LanVidCore.xcframework`: `LANVidSenderEngine`, `LANVidReceiverEngine`, and `LANVidPublicBroadcaster`) powers all network video preview and public broadcasting.

---

## Section 0: Wi-Fi Perfection, Protocol Benchmarking & Harsh Chaos Testing Mandate
- [x] **0.1** `[StudioLANVid / StudioLANVidTests]` **Wi-Fi Chaos Impairment Harness (`LANVidUDPChaosProxy`)**: Simulates realistic 802.11 Wi-Fi impairments over bidirectional UDP sockets: Gilbert-Elliott burst packet loss (`2%–15%`), random loss, CSMA/CA airtime jitter (`5–50 ms`), and packet reordering while preserving return `LVSP` `kPing`/`kPong` and `kFeedback`/PLI packets. *(Verified in `StudioLANVidTests`)*
- [x] **0.2** `[StudioLANVid / StudioLANVidTests]` **Multi-Codec Zero-Copy & FEC Resilience Verification**: Runs live `LANVidSenderEngine -> LANVidReceiverEngine` streaming across `.dct`, `.h264`, and `.h265` with NV12 and BGRA `CVPixelBuffer` inputs and congested Wi-Fi simulation proving XOR FEC recovery (`fecRecovered > 0`), PLI recovery, and continuous clean frame delivery. *(Verified in `StudioLANVidTests`)*
- [x] **0.3** `[StudioCore / StudioCoreTests]` **Wi-Fi Resilient Clock Sync**: Minimum-RTT sliding-window outlier rejection + linear regression drift (ppm) estimator achieving `< 1 ms` offset error under `±30 ms` asymmetric Wi-Fi jitter. *(Verified under `±35 ms` asymmetric jitter + `+45 ppm` skew in `StudioCoreNetworkChaosTests`)*
- [x] **0.4** `[StudioCore / StudioCoreTests]` **Wi-Fi Resilient Pipelined File Transfer**: Sliding-window encrypted chunked file transfer with dead-peer heartbeat detection, automatic reconnect, exact byte-offset resume after mid-transfer socket kills, corrupt-byte rejection, and full-file SHA-256 verification. *(Verified across 3 mid-transfer socket/GCM kills + CRC32 corruption on 6 MB file in `StudioCoreNetworkChaosTests`)*
- [x] **0.5** `[StudioCore / StudioMedia / StudioMediaTests]` **Wi-Fi Resilient Live Audio Stream**: Jitter-buffered, sequence-numbered, loss-concealed live iPhone Mic → Mac Mixer stream (`MicrophoneCaptureStreamer` + `AdaptiveAudioJitterBuffer`) + verified Mac Mixer → iPhone Gallery audio transfer & muxing (`PhotosMediaService.finalizeAndSaveTakeToIPhonePhotos`) synchronized via shared clock model. *(Verified in `StudioCoreNetworkChaosTests` & `StudioMediaAudioMetronomeAndNLETests`)*

---

## Section 1: Камеры и подключение (Cameras & Connection)
- [x] **1.1** `[Apps / StudioMacUI / StudioIOSUI]` Two distinct native apps: **iPhone Studio** for Mac (`com.pashamac.iphonestudio.mac`) and **iPhone Studio Camera** for iPhone (`com.pashamac.iphonestudio.camera`). *(Verified cleanly via `xcodegen` + `xcodebuild` for `platform=macOS`, `generic/platform=iOS` signed with `9SN7V4SC2S`, and `generic/platform=iOS Simulator`)*
  - *Verification*: `xcodegen generate` + `xcodebuild` builds both macOS and iOS targets cleanly.
- [x] **1.2** `[StudioMedia / StudioMacUI]` Video source selection on Mac: paired/discovered iPhone camera, built-in FaceTime HD Camera, or any other available Mac camera (`selectMacCameraSource(sourceID:)`). *(Verified in `StudioMediaAudioMetronomeAndNLETests` & `StudioMacControllerAndUITests`)*
  - *Verification*: `CameraCaptureManager` enumerates Mac `AVCaptureDevice` cameras + network Bonjour iPhones; `StudioMacTests` verifies source switching.
- [x] **1.3** `[StudioCore / StudioIOSUI / StudioMacUI]` Local network discovery of phones via Bonjour (`_iphonestudio._tcp`), selecting iPhone by name on Mac, and editing the display name on the iPhone with immediate Bonjour TXT/service update + connected Mac badge sync. *(Verified live in `StudioEndToEndMacIOSIntegrationTests` & `StudioCoreNetworkChaosTests`)*
  - *Verification*: `StudioCoreTests` verifies Bonjour publish, browse, TXT parsing, and live display name update propagation.
- [x] **1.4** `[StudioCore / StudioIOSUI / StudioMacUI]` First-time pairing by 6-digit code, automatic reconnection of trusted pair, manual reconnect button, reset pairing (unpair), and disconnecting Mac directly from the iPhone. *(Verified live in `StudioEndToEndMacIOSIntegrationTests` — immediate pre-PIN sheet trigger on iPhone, user-initiated disconnect suppression, and trusted fresh-relaunch Bonjour auto-reconnect without PIN)*
  - *Verification*: `StudioCoreTests` verifies PIN handshake (valid PIN succeeds, wrong PIN rejected), trusted auto-reconnect without PIN, manual reconnect, unpair revocation, and iPhone-initiated disconnect.
- [x] **1.5** `[StudioCore / StudioLANVid]` Operation over Wi-Fi AND over any available wired network route between devices (`includePeerToPeer = false` for NECP UDP stability, unrestricted Wi-Fi + wired Ethernet/USB bridge interfaces, preferring lowest-RTT wired route when present). *(Verified in `StudioCoreNetworkChaosTests`)*
  - *Verification*: `StudioCoreTests` verifies multi-interface endpoint selection & Wi-Fi/wired parameter configuration.
- [x] **1.6** `[StudioCore]` Encrypted control and file transfer channel (`AES-256-GCM` over ephemeral `X25519` + pairing secret `HKDF-SHA256`), plus integrity verification (`SHA-256`) of received files. *(Verified in `StudioCoreNetworkChaosTests`)*
  - *Verification*: `StudioCoreTests` verifies ciphertext confidentiality, tamper/bit-flip rejection, mid-stream socket kill + resume, and SHA-256 mismatch detection.

---

## Section 2: Параметры съёмки (Capture Parameters)
- [x] **2.1** `[StudioCore / StudioMedia]` Physical iPhone lens selection: Main `1×`, Ultra Wide `0.5×`, Front, and other available lenses on the device (`2×`, `3×`, `5×` Telephoto). *(Verified in `StudioCoreDomainAndLocalizationTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies `PhysicalLens` discovery and physical device switching without virtual triple-cam black-box lock-in.
- [x] **2.2** `[StudioCore / StudioMedia]` Recording resolution selection: `480p`, `720p`, `Full HD (1080p)`, `2K/1440p` (native or hardware-scaled from 4K format), and `4K (2160p)` according to camera capabilities. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies format/scaler pipeline produces exact pixel dimensions for all 5 resolutions.
- [x] **2.3** `[StudioCore / StudioMedia]` Selection of `30`, `60`, or `120` fps considering lens and resolution; for Mac cameras, FPS list dynamically built from camera's supported formats. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioCoreTests` & `StudioMediaTests` verify capability filtering per lens/resolution and dynamic Mac format FPS extraction.
- [x] **2.4** `[StudioCore / StudioMedia]` Selection of available video codec including `H.264`, `HEVC`, and `H.264 Compatibility Mode` (`h264Compatible`). *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` encodes real sample frames in all 3 codec modes and inspects output `CMFormatDescription` (`avc1` Baseline/Main vs High vs `hvc1`).
- [x] **2.5** `[StudioCore / StudioMedia]` Target recording bitrate selection in Mbps, dynamically dependent on codec, resolution, and FPS. *(Verified in `StudioCoreDomainAndLocalizationTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioCoreTests` verifies `BitrateTable.availableMbps(codec:resolution:fps:)` across combinations; `StudioMediaTests` verifies `AVAssetWriter` / `VTCompressionSession` average bitrate configuration.
- [x] **2.6** `[StudioMedia]` Horizontal (landscape) and vertical (portrait) capture support, plus dedicated **SDR Rec.709** pipeline (`sRGB`/ITU-R 709 color space, HDR disabled) for predictable preview and recording brightness. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies portrait (`1080×1920`) & landscape (`1920×1080`) dimensions and Rec.709 color attachments on preview buffers and recorded MOV tracks.
- [x] **2.7** `[StudioCore / StudioMacUI / StudioIOSUI]` Bidirectional control of camera parameters from both Mac and iPhone. *(Verified live in `StudioEndToEndMacIOSIntegrationTests`)*
  - *Verification*: `StudioCoreTests` / `StudioMacTests` / `StudioIOSTests` verify state mutations on either side synchronize deterministically to peer.

---

## Section 3: Предпросмотр и LANVid (Preview & LANVid)
- [x] **3.1** `[StudioMacUI / StudioIOSUI]` Live video monitor on Mac and full-screen camera preview on iPhone. *(Verified live over `LANVidSenderEngine -> LANVidReceiverEngine` in `StudioLANVidTests` & `StudioEndToEndMacIOSIntegrationTests`)*
  - *Verification*: UI & media rendering pipeline tests verify live pixel buffer delivery on Mac monitor and fullscreen layer on iPhone.
- [x] **3.2** `[StudioCore / StudioMedia]` Independent settings for recording resolution and preview resolution. *(Verified simultaneous 4K local MOV + 480p Light preview in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies simultaneous high-res (e.g. 4K) local MOV recording while preview encoder outputs independent lower preset (e.g. `720p Smooth`).
- [x] **3.3** `[StudioCore / StudioLANVid / StudioMedia]` Five exact preview presets: `480p Light`, `720p Smooth`, `1080p Detailed`, `1440p 2K`, and `2160p 4K`. *(Verified in `StudioCoreTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioCoreTests` verifies exact preset labels, dimensions, and max FPS caps.
- [x] **3.4** `[StudioLANVid / StudioMedia]` High-speed low-latency LANVid (`LVSP v1`) preview transmission up to `60 fps` according to camera, device, and network capabilities (120 fps capture cleanly throttles preview to `<= 60 fps`). *(Verified zero-copy `LANVidSenderEngine -> LANVidUDPChaosProxy -> LANVidReceiverEngine` + 120->60 decimation in `StudioLANVidTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioLANVidTests` & `StudioMediaTests` verify real hardware encode/decode over `LanVidCore` up to 60 fps and 120→60 decimation.
- [x] **3.5** `[StudioLANVid]` Private LANVid stream for the paired Mac, with automatic resolution downgrade when network bandwidth is insufficient. *(Verified in `StudioLANVidTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioLANVidTests` verifies `LANVidAdaptiveController` automatic preset step-down & step-up recovery under Wi-Fi chaos impairment.
- [x] **3.6** `[StudioLANVid / StudioMedia / StudioIOSUI]` Public LANVid broadcast (`LANVidPublicBroadcaster` + UDP `5099` LAN receiver discovery) from iPhone for third-party receivers, with separate toggle switch, receiver scanner / IP:Port target, and quality selector on the phone. *(Verified live in `StudioLANVidTests` & `StudioIOSBaselineTests`)*
  - *Verification*: `StudioLANVidTests` verifies live UDP auto-discovery (`LANVidDiscovery.scanOnce`) and `LANVidPublicBroadcaster` streaming to discovered and explicit third-party LANVid receivers!
- [x] **3.7** `[StudioLANVid / StudioMedia]` Fallback JPEG preview before LANVid frames arrive and during prolonged LANVid signal loss (`> 1.5 s`), returning automatically to LANVid when recovered. *(Verified in `StudioLANVidTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioLANVidTests` verifies initial warmup JPEG delivery, strict JPEG rejection during active LANVid streaming, signal-loss switch to JPEG, and instant switch back to LANVid on frame arrival.
- [x] **3.8** `[StudioCore / StudioLANVid / StudioMacUI]` Display of actual preview resolution and FPS, byte-measured JPEG bitrate, and LANVid telemetry bitrate (`.measuredLANVidMbps` when `mbps > 0`, otherwise `.unavailableForLANVid`). *(Verified in `StudioCoreTests`, `StudioLANVidTests`, `StudioMacNetworkTakesAndNLETests`, and `StudioIOSBaselineTests`)*
  - *Verification*: `StudioCoreTests` & `StudioLANVidTests` assert `PreviewTelemetry.networkBitrate` invariants for `.lanvidPrivate` and exact byte/sec math during JPEG fallback.
- [x] **3.9** `[StudioLANVid / StudioMedia]` Dropping stale frames (1-slot latest-frame coalescing mailbox on `LANVidSenderEngine`) to minimize latency without blocking the camera thread. *(Verified in `StudioLANVidTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioLANVidTests` injects burst backpressure and verifies superseded unencoded frames increment `droppedStaleFrames` rather than blocking capture.

---

## Section 4: Зум и композиция (Zoom & Composition)
- [x] **4.1** `[StudioMedia / StudioMacUI / StudioIOSUI]` Camera zoom within the range supported by the active lens (`minZoomFactor ... maxZoomFactor`). *(Verified in `StudioMacControllerAndUITests` & `StudioIOSBaselineTests`)*
  - *Verification*: `StudioCoreTests` & `StudioMediaTests` verify lens-clamped zoom factor application.
- [x] **4.2** `[StudioCore / StudioMacUI]` Mouse region selection (marquee drag) preserving the source aspect ratio. *(Verified in `StudioMacControllerAndUITests` & `MacMonitorAndMinimapView`)*
  - *Verification*: `StudioCoreTests` verifies arbitrary drag rectangles normalize into aspect-locked `NormalizedCropRect` within `[0, 1]`.
- [x] **4.3** `[StudioCore / StudioMacUI]` Quick zoom-in via double-click at target point; reset crop via Reset button or `Escape` key. *(Verified in `StudioMacControllerAndUITests` & `StudioMacRootView`)*
  - *Verification*: `StudioCoreTests` & `StudioMacTests` verify centered double-click zoom clamping and `Escape`/button reset to `.fullFrame`.
- [x] **4.4** `[StudioMacUI]` Full-frame minimap with semi-transparent rectangle of the current crop region (visible **only** when cropping is active per Section 9.10). *(Verified in `StudioMacControllerAndUITests` & `MacMonitorAndMinimapView`)*
  - *Verification*: `StudioMacTests` verifies minimap visibility == `cropRect.isCropped`.
- [x] **4.5** `[StudioCore / StudioMacUI]` Dragging crop rectangle inside minimap to reframe, plus `+` and `−` zoom buttons. *(Verified in `StudioMacControllerAndUITests` & `MacMonitorAndMinimapView`)*
  - *Verification*: `StudioCoreTests` & `StudioMacTests` verify pan bounds clamping and `+`/`−` zoom step mutations.
- [x] **4.6** `[StudioCore / StudioMacUI]` Dragging minimap with visible snap feedback, pinning in any of the 4 corners, and resizing minimap by dragging its edge. *(Verified in `StudioMacControllerAndUITests` & `MacMonitorAndMinimapView`)*
  - *Verification*: `StudioMacTests` verifies 4-corner nearest-quadrant snap calculation and width resize clamping.
- [x] **4.7** `[StudioMedia]` Applying selected crop AND its live movements (`[CropKeyframe]`) during the take to the final output video. *(Verified by decoded RGB pixel sampling across Red -> Green -> Yellow quadrants in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` records synthetic color-quadrant video with moving `CropKeyframe` path, renders output MOV, and samples decoded pixel colors across timestamps to prove dynamic crop motion was applied!
- [x] **4.8** `[StudioMedia / StudioMacUI]` When saving on Mac: option to additionally keep and separately export the uncropped full-frame video (`keepFullFrameWhenCropped`). *(Verified in `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies both `<Take>.mov` (cropped) and `<Take>_FullFrame.mov` (uncropped) are exported and playable.

---

## Section 5: Запись и файлы (Recording & Files)
- [x] **5.1** `[StudioCore / StudioMedia / StudioMacUI / StudioIOSUI]` Start recording from Mac or iPhone, Pause, Resume, Stop, and Cancel take. *(Verified live in `StudioEndToEndMacIOSIntegrationTests`, `StudioMacNetworkTakesAndNLETests`, and `StudioIOSBaselineTests`)*
  - *Verification*: `StudioMediaTests` verifies pause-compensated `CMTime` continuity across multiple Pause/Resume cycles and bidirectional command execution.
- [x] **5.2** `[StudioCore / StudioMacUI / StudioIOSUI]` Cancel during preparation or active recording with confirmation dialog before deleting media. *(Verified in `StudioMacNetworkTakesAndNLETests` & `StudioIOSBaselineTests`)*
  - *Verification*: `StudioMacTests` & `StudioIOSTests` verify cancel transitions to confirmation state first and deletes temporary files only upon confirmation.
- [x] **5.3** `[StudioMedia]` Recording original quality on iPhone completely independent of network preview quality or Wi-Fi congestion. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies local recorder file remains full resolution/bitrate/FPS even when preview downgrades to `480p Light` or drops packets.
- [x] **5.4** `[StudioMedia / StudioIOSUI]` Standalone autonomous recording by the phone (disconnected from Mac) saving directly to iPhone «Фото» (`PHPhotoLibrary`). *(Verified in `StudioMediaAudioMetronomeAndNLETests` & `StudioIOSBaselineTests`)*
  - *Verification*: `StudioMediaTests` & `StudioIOSTests` verify standalone recording lifecycle and Photos saver integration.
- [x] **5.5** `[StudioCore / StudioMacUI / StudioIOSUI]` Destination selection for iPhone camera: Mac Folder or iPhone Photos Gallery. *(Verified live for both `.macFolder` and `.iPhonePhotos` in `StudioEndToEndMacIOSIntegrationTests`)*
  - *Verification*: State sync & take router tests verify both destinations.
- [x] **5.6** `[StudioCore / StudioMedia]` When saving to iPhone Gallery with Mac Mixer connected: finished mixed audio is transmitted from Mac to iPhone over Wi-Fi, and final MOV is muxed on iPhone before saving to Photos. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` runs end-to-end simulated iPhone video + Mac mixed stereo audio transfer → iPhone `TakeAssembler` MOV muxing and verifies resulting MOV contains video + Mac audio tracks!
- [x] **5.7** `[StudioCore / StudioMedia]` When saving on Mac: fetches original video from iPhone over encrypted resumable transfer and assembles MOV with Mac stereo mix; for local Mac webcam, records directly on Mac. *(Verified in `StudioCoreNetworkChaosTests` & `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` verifies both remote-iPhone-transfer assembly and local-Mac-camera direct MOV recording.
- [x] **5.8** `[StudioMacUI]` Custom filename, Save Folder selection (`NSOpenPanel`), Open File, and Show in Finder (`activateFileViewerSelecting`). *(Verified in `StudioMacControllerAndUITests` & `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` verifies filename sanitization/numbering, folder bookmark persistence, and Finder/Open actions.
- [x] **5.9** `[StudioMedia]` Compact format `H.264 + MPEG-4 AAC 160 kbps`, plus stereo audio `PCM 16-bit` or `PCM 24-bit` in MOV. *(Verified in `StudioMediaVideoAndCompositionTests`)*
  - *Verification*: `StudioMediaTests` exports MOVs in all 3 audio formats (`aac` 160k, `lpcm` 16-bit, `lpcm` 24-bit) and inspects `CMAudioFormatDescription` bit depth / codec.
- [x] **5.10** `[StudioMedia]` Optional saving of separate raw source audio stems on Mac in **48 kHz / 24-bit** PCM. *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies generated stem WAV files have `sampleRate == 48_000` and `bitsPerChannel == 24`.
- [x] **5.11** `[StudioCore / StudioMedia]` Clock synchronization between Mac and iPhone + audio drift compensation (`AudioDriftResampler`) for long recordings. *(Verified over 10-minute `+62.5 ppm` / `-80 ppm` drifted audio with `<= 1` sample error and `> 65 dB` SNR in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` injects `+60 ppm` clock skew across simulated long recording and verifies resampled audio duration matches video duration within `< 1 ms`!
- [x] **5.12** `[StudioCore / StudioMedia / StudioMacUI / StudioIOSUI]` Free disk space monitoring, **Incomplete Takes Journal**, retry saving after connection drop, and options to **Defer** or **Delete** an incomplete take. *(Verified in `StudioCoreNetworkChaosTests`, `StudioMacNetworkTakesAndNLETests`, and `StudioIOSBaselineTests`)*
  - *Verification*: `StudioCoreTests` kills transfer socket at 45%, verifies journal persistence across restart, resumes from exact 45% byte offset to 100% with valid SHA-256, and tests Defer/Delete actions + low-disk-space threshold guard.

---

## Section 6: Аудиомикшер (Audio Mixer)
- [x] **6.1** `[StudioMedia]` Simultaneous recording of iPhone microphone (`MicrophoneCaptureStreamer`) and inputs of Mac-connected audio devices (`MacHardwareAudioInputPump` AUHAL + `LockFreeMultiChannelRingBuffer`). *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` mixes live streamed iPhone mic buffer + local Mac audio input streams simultaneously into Master Stereo Out and separate stems.
- [x] **6.2** `[StudioCore / StudioMedia / StudioMacUI / StudioIOSUI]` Adding (`+`) and removing (`×`) audio sources, selecting device and specific input. *(Verified in `StudioMacControllerAndUITests` & `StudioIOSBaselineTests`)*
  - *Verification*: `StudioCoreTests` & `StudioMediaTests` verify dynamic source strip addition, routing, and removal.
- [x] **6.3** `[StudioMedia]` System channel names queried from CoreAudio/AVAudioSession (`CoreAudioDeviceCatalog`), with **separate lists of Mono inputs and Stereo inputs**. *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies device descriptor separates `monoInputs` and `stereoInputs` preserving system channel labels.
- [x] **6.4** `[StudioCore / StudioMedia]` **Overlapping Stereo Pairs** of adjacent channels: `1–2`, `2–3`, `3–4`, and so on (`(i, i+1)` for `1 <= i < N`). *(Verified in `StudioCoreDomainAndLocalizationTests` & `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioCoreTests` verifies an 8-channel device produces exact stereo pairs `1–2, 2–3, 3–4, 4–5, 5–6, 6–7, 7–8`, and `StudioMediaTests` verifies channel extraction from interleaved/non-interleaved multi-channel buffers for pair `2–3`!
- [x] **6.5** `[StudioCore / StudioMedia / StudioMacUI]` Single level meter for Mono sources; separate Left and Right level meters for Stereo sources. *(Verified in `MacInspectorView`, `IOSRemoteMixerSectionView`, and `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` & `StudioMacTests` verify `.mono(peak, rms)` vs `.stereo(leftPeak, leftRMS, rightPeak, rightRMS)`.
- [x] **6.6** `[StudioCore / StudioMedia]` Volume per source, Pan for Mono, Balance for Stereo, and Return to Center (`0.0`). *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies equal-power pan law on mono signal, L/R balance attenuation on stereo signal, and exact center reset.
- [x] **6.7** `[StudioMedia]` Per-source delay compensation on Mac from **−150 ms to +150 ms in 1 ms steps** (`AudioDelayRingBuffer`). *(Verified Dirac impulse sample offsets `-7200 .. +7200` samples at `48 kHz` in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` injects a Dirac impulse on two channels (`-50 ms` vs `+75 ms` relative to `0 ms` reference) and verifies exact `(125 ms * 48 = 6000)` sample separation in mixed output!
- [x] **6.8** `[StudioCore / StudioMedia / StudioMacUI / StudioIOSUI]` Mute and Solo with exact color indication — **Red for Mute**, **Yellow for Solo**. *(Verified in `MacInspectorView`, `IOSRemoteMixerSectionView`, and `StudioMacControllerAndUITests`)*
  - *Verification*: `StudioMediaTests` verifies Mute/Solo truth table DSP; UI tests verify `.red` Mute and `.yellow` Solo styling.
- [x] **6.9** `[StudioMedia]` **"Keep Speech" («Оставить речь»)** post-recording processing for selected source: speech recognition + VAD and smooth non-speech ducking after recording (`KeepSpeechProcessor`). *(Verified `>= 18 dB` non-speech attenuation, `< 1 dB` speech preservation, and click-free raised-cosine transitions in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` feeds synthetic speech-like formant bursts alternating with background noise/hum into `KeepSpeechProcessor` and verifies speech regions remain unity (`0 dB` ± `1 dB`), non-speech regions duck smoothly by `>= 18 dB`, and gain transitions have zero click discontinuities!
- [x] **6.10** `[StudioCore / StudioMedia / StudioMacUI]` Master `Stereo Out` with sample rate selection (`44.1` or `48 kHz`) and output format (`AAC`, `PCM 16-bit`, or `PCM 24-bit`). *(Verified in `MacInspectorView` & `StudioMacControllerAndUITests`)*
  - *Verification*: `StudioMediaTests` verifies Master Stereo Out renders valid 44.1kHz and 48kHz outputs in all 3 formats.
- [x] **6.11** `[StudioMedia / StudioMacUI]` Live monitoring toggle and Mac output device selection. *(Verified in `MacInspectorView` & `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies CoreAudio output device enumeration and monitoring engine gate.
- [x] **6.12** `[StudioCore / StudioIOSUI / StudioMacUI]` Remote mixer control from iPhone: sources, inputs, volume, pan/balance, Mute, Solo, speech processing («Оставить речь»), and Master sample rate & bit depth/format. *(Verified live in `StudioEndToEndMacIOSIntegrationTests` & `StudioIOSBaselineTests`, including preservation of authoritative Mac Mixer & Metronome on `.stateSnapshot`)*
  - *Verification*: `StudioIOSTests` & `StudioCoreTests` verify every remote mixer mutation from iPhone applies to Mac `MixerState` and echoes updated state/meters back to iPhone.

---

## Section 7: Метроном (Metronome)
- [x] **7.1** `[StudioCore / StudioMedia]` Turning metronome ON and OFF during an active take, preserving those exact active intervals in the recording (`StudioMetronomeEngine`). *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` toggles metronome ON at `1.0s`, OFF at `3.0s`, ON at `4.5s` during a `6.0s` take and verifies silent samples in `[0..1s)` and `[3.0..4.5s)` and exact beat clicks in `[1.0..3.0s)` and `[4.5..6.0s)`!
- [x] **7.2** `[StudioCore / StudioMacUI]` Tempo from `1` to `999` BPM, manual text input applied **only on Enter**, with separate display of the currently active tempo. *(Verified in `MacToolbarAndSheetsView` & `StudioMacControllerAndUITests`)*
  - *Verification*: `StudioMacTests` verifies typing `"145"` without pressing Enter leaves `activeBPM` unchanged while displaying pending input, and pressing Enter commits `activeBPM = 145` (clamped `1...999`).
- [x] **7.3** `[StudioCore / StudioMedia / StudioMacUI]` `1` to `8` beats per bar, accent on any combination of beats, and Reset All Accents button. *(Verified in `MacToolbarAndSheetsView` & `StudioMacControllerAndUITests`)*
  - *Verification*: `StudioCoreTests` & `StudioMediaTests` verify beat patterns `1..8`, arbitrary accent bitmasks (e.g. `[true, false, false, true, false]`), accented amplitude/pitch distinction, and `resetAllAccents()`.
- [x] **7.4** `[StudioCore / StudioMedia]` Nine distinct sounds: `wood` (деревянный), `digital` (цифровой), `soft` (мягкий), `sharp` (резкий), `thin` (тонкий), `wide` (широкий клик), `kick` (бочка), `snare` (малый барабан), and `hiHat` (хай-хэт). *(Verified spectral centroids & distinct signatures across all 9 voices in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` synthesizes each of the 9 sounds, asserting non-zero energy, zero NaNs/clipping, and distinct spectral centroids / waveform signatures across all 9 voices!
- [x] **7.5** `[StudioMedia]` Metronome volume control, option to record click into Master Mix, AND automatic separate `48 kHz / 24-bit` stem track when saving separate source stems is enabled. *(Verified in `StudioMediaAudioMetronomeAndNLETests`)*
  - *Verification*: `StudioMediaTests` verifies `recordInMasterMix == false` excludes click from Master MOV while still writing `<Take>_Metronome.wav` (`48 kHz / 24-bit`) when stems are enabled, and `recordInMasterMix == true` includes click in Master MOV.

---

## Section 8: Сетапы, дубли и монтаж (Setups, Takes & NLE Editing)
- [x] **8.1** `[StudioCore / StudioMacUI]` Named shooting setups (`StudioSetup`) persisting: device, camera/lens, recording mode, zoom, crop, preview quality, mixer, sample rate & bit depth, folder, and save options. *(Verified in `StudioMacControllerAndUITests`)*
  - *Verification*: `StudioCoreTests` & `StudioMacTests` verify round-trip persistence and full state restoration when switching setups.
- [x] **8.2** `[StudioCore / StudioMacUI]` Reference frame («Эталонный кадр») per setup: image capture and semi-transparent "Ghost Frame" («призрак кадра») overlay for repeating composition. *(Verified in `StudioMacControllerAndUITests` & `MacMonitorAndMinimapView`)*
  - *Verification*: `StudioMacTests` verifies capturing current frame to disk for active setup and toggling ghost frame overlay opacity.
- [x] **8.3** `[StudioCore / StudioMedia / StudioMacUI]` Latest Take Card: filename, status, file parameters, **actual measured average bitrate of the video track**, and available actions (`Open`, `Show in Finder`, `Edit`). *(Verified in `MacBottomRecordingBarView` & `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMediaTests` & `StudioMacTests` verify `measuredVideoAverageBitrateMbps` matches real encoded video track size/duration within tolerance and populates the Latest Take Card.
- [x] **8.4** `[StudioMacUI]` Recent Takes list: open file, open in Editor, move to Trash with confirmation dialog. *(Verified in `MacToolbarAndSheetsView` & `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` verifies list management, editor handoff, and confirmation-gated Trash deletion.
- [x] **8.5** `[StudioCore / StudioMedia / StudioIOSUI / StudioMacUI]` Fetching video from iPhone for editing on Mac, including selecting video imported from «Фото» (`PhotosPicker` on iPhone transferred to Mac or local Photos/file import on Mac). *(Verified in `IOSSettingsSheet`, `StudioIOSBaselineTests`, and `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioCoreTests` & `StudioMacTests` verify end-to-end encrypted transfer of an imported iPhone video directly into Mac's NLE Editor.
- [x] **8.6** `[StudioMedia / StudioMacUI]` Built-in Mac Editor: video track + separate individual audio tracks when saved source stems exist. *(Verified in `StudioNLEEditorView` & `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` opens a take with 3 saved 48kHz/24-bit stems and verifies Editor initializes 1 video lane + 3 independent stem lanes.
- [x] **8.7** `[StudioCore / StudioMacUI]` Play/Pause, timeline scrubbing, In and Out points, Trim Start & Trim End, **Cut Middle with Ripple Splice**, and **Undo Cut**. *(Verified in `StudioNLEViewModel`, `StudioNLEEditorView`, and `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioCoreTests` & `StudioMacTests` verify exact `keptSegments` math for Trim Start, Trim End, multiple Cut Middle ripple splices, and multi-step `undoCut()`.
- [x] **8.8** `[StudioMedia / StudioMacUI]` Independent audio track edits: Volume, Pan, and Mute per track. *(Verified by Goertzel spectral assertions in `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` verifies per-track mute/gain/pan affect rendered audio output independently.
- [x] **8.9** `[StudioMedia / StudioMacUI]` Chain of installed **Audio Units (`AUv2`/`AUv3`)** effects on each audio track, parameter configuration, and effect removal. *(Verified with real Apple `AULowPass` parameter inspection & editing in `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` instantiates real system Apple Audio Units (e.g. `AULowPass` / `AUDelay` / `AUDynamicsProcessor` / `AUParametricEQ`), modifies an `AUParameter` value, verifies parameter persistence, and removes an effect from the chain!
- [x] **8.10** `[StudioMedia / StudioMacUI]` Live preview of the edited version, **Revert to Original**, and **Export Result to MOV**. *(Verified in `StudioNLEViewModel`, `StudioNLEEditorView`, and `StudioMacNetworkTakesAndNLETests`)*
  - *Verification*: `StudioMacTests` trims + cuts middle + applies an `AULowPass` Audio Unit effect on an audio track, exports to `.mov`, and verifies the exported `.mov` has the exact spliced duration, playable video track, and AU-filtered audio!

---

## Section 9: Интерфейс Mac (Mac Interface)
- [x] **9.1** `[StudioMacUI]` Main window with Video Monitor on the left and collapsible Inspector on the right, plus dedicated Full Screen button (`StudioMacRootView` & `MacMonitorAndMinimapView`).
- [x] **9.2** `[StudioMacUI]` `Camera` / `Mixer` switcher at the top of the Inspector (`MacInspectorView`).
- [x] **9.3** `[StudioMacUI]` Camera settings grouped into 4 distinct panels: Capture (Съёмка), Preview (Предпросмотр), Zoom (Зум), and Save (Сохранение) (`MacInspectorView`).
- [x] **9.4** `[StudioMacUI]` Human-readable lens and resolution names, numeric bitrate (Mbps), menus restricted to valid combinations for the selected camera (`MacInspectorView` & `MacStudioController.availableCameraCombinations`).
- [x] **9.5** `[StudioMacUI]` Card per audio source, `+` button to add source, and `×` cross on card to remove source (`MacInspectorView`).
- [x] **9.6** `[StudioMacUI]` Additional Balance/Pan and Delay (`−150..+150 ms`) parameters expand inside each source card; Master `Stereo Out` pinned at the bottom (`MacInspectorView`).
- [x] **9.7** `[StudioMacUI]` Bottom Recording Bar with `REC`, `Pause`, `Stop`, `Cancel`, timer, and format summary (`MacBottomRecordingBarView`).
- [x] **9.8** `[StudioMacUI]` Explicit `Save Folder` label and button showing folder name; Latest Take Card appears directly above the bottom recording bar (`MacBottomRecordingBarView`).
- [x] **9.9** `[StudioMacUI]` Top toolbar with Language, Setups, Takes, Metronome, Device selector, and Inspector toggle (`MacToolbarAndSheetsView`).
- [x] **9.10** `[StudioMacUI]` Minimap appears **only when cropping is active** (`cropRect.isCropped`); Ghost Frame («призрак кадра») is inside the **submenu of the active Setup** (`MacMonitorAndMinimapView` & `MacToolbarAndSheetsView`).
- [x] **9.11** `[StudioMacUI]` Keyboard shortcuts: `⌘R` to start recording, `⌘.` to stop recording, and `Escape` to reset cropping (`iPhoneStudioMacApp`, `MacBottomRecordingBarView`, `StudioMacRootView`).
- [x] **9.12** `[StudioMacUI]` Status and error banners with Retry and Dismiss/Close buttons, deletion/cancel confirmation dialogs, and disabling of unavailable actions (`StudioMacRootView` & `MacBottomRecordingBarView`).

---

## Section 10: Интерфейс iPhone и языки (iPhone Interface & Languages)
- [x] **10.1** `[StudioIOSUI]` Camera feed fills screen; controls gathered in bottom translucent **Liquid Glass** panel (`#available(iOS 26.0, *)` `.glassEffect` + `.ultraThinMaterial` fallback for earlier iOS) (`StudioIOSRootView` & `LiquidGlassLayoutAndStyling`).
- [x] **10.2** `[StudioIOSUI]` Bottom panel **preserves constant width** when connecting/disconnecting to Mac; its **height adapts** to content (`LiquidGlassBottomPanelLayoutCalculator` & `LiquidGlassBottomPanel`).
- [x] **10.3** `[StudioIOSUI]` Bottom panel hosts: connection state, capture parameters, Public LANVid broadcast indicator, recording controls, Settings button, and Language globe button (`LiquidGlassBottomPanel`).
- [x] **10.4** `[StudioIOSUI]` Dedicated Settings screen for: Camera, Public LANVid broadcast, Save destination (plus Photos-to-Mac editor transfer), and Remote Mixer (`IOSSettingsSheet` & `IOSRemoteMixerSectionView`).
- [x] **10.5** `[StudioIOSUI / StudioMacUI]` Device name editing, first-time pairing PIN confirmation, and disconnecting from Mac directly on the phone. *(Verified live in `StudioEndToEndMacIOSIntegrationTests` & `StudioIOSBaselineTests`)*
- [x] **10.6** `[StudioCore / StudioMacUI / StudioIOSUI]` **English by default** (`en`), plus **Ukrainian** (`uk`) and **Russian** (`ru`); selected language saved independently on Mac and iPhone. *(Verified in `StudioCoreDomainAndLocalizationTests`, `StudioMacControllerAndUITests`, and `StudioIOSBaselineTests`)*
  - *Verification*: `StudioCoreTests`, `StudioMacTests`, and `StudioIOSTests` verify default `en`, complete `en`/`uk`/`ru` key coverage (zero missing/raw keys), and independent persistence unaffected by peer state sync.
