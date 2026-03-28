# CallRecorder

A lightweight macOS menu bar app that records call audio (Zoom, Teams, Google Meet, etc.) locally using ScreenCaptureKit, transcribes it offline using whisper.cpp, and optionally summarizes it via the Claude API.

**No bots, no meeting invites** — just start recording while you're already in a call.

## Requirements

- macOS 13.0 (Ventura) or later
- Xcode 15+ (to build)
- [whisper.cpp](https://github.com/ggerganov/whisper.cpp) installed locally

## Setup

### 1. Build the app

```bash
# Open in Xcode
open CallRecorder.xcodeproj

# Or build from command line
xcodebuild -scheme CallRecorder -configuration Release build
```

### 2. Install whisper.cpp

```bash
# Via Homebrew
brew install whisper-cpp

# Or build from source
git clone https://github.com/ggerganov/whisper.cpp.git
cd whisper.cpp
make -j
```

### 3. Download the Whisper model

On first launch, CallRecorder will prompt you to download the model. You can also download it manually:

```bash
mkdir -p ~/CallRecorder/Models
curl -L -o ~/CallRecorder/Models/ggml-base.en.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
```

The base.en model is ~150 MB and optimized for English transcription with Metal GPU acceleration.

### 4. Add your Claude API key (optional)

To enable AI-powered meeting summarization:

1. Get an API key from [console.anthropic.com](https://console.anthropic.com)
2. Open CallRecorder Settings (gear icon in the popover)
3. Go to the **API Key** tab and enter your key
4. The key is stored securely in the macOS Keychain — never in plaintext

## Usage

1. **Start recording**: Click the mic icon in the menu bar, then click "Start Recording"
2. **Stop recording**: Click the red dot, then click "Stop Recording" (or wait — recording auto-stops after 5 minutes of silence)
3. **Transcribe**: Happens automatically if enabled in Settings, or click "Transcribe" on any session
4. **Summarize**: Click "Summarize" on a transcribed session to get action items, key decisions, and a 3-sentence summary

## Permissions

CallRecorder requires two macOS permissions:

- **Screen Recording** — to capture system audio from calls
- **Microphone** — to capture your microphone input

Grant these in **System Settings > Privacy & Security** when prompted.

## File Structure

Recordings are saved to `~/CallRecorder/Recordings/` by default:

```
~/CallRecorder/
├── Recordings/
│   ├── 2024-01-15_14-32_recording.m4a    # Audio
│   ├── 2024-01-15_14-32_recording.txt    # Transcript
│   └── 2024-01-15_14-32_recording_summary.md  # Summary
├── Models/
│   └── ggml-base.en.bin                   # Whisper model
└── sessions.json                          # Session metadata
```

## Privacy

- All audio is recorded and stored **locally only**
- Transcription runs **entirely offline** via whisper.cpp
- Summarization sends transcript text to the Claude API only when you explicitly click "Summarize"
- No cloud sync, no accounts, no analytics, no telemetry
- API key stored in macOS Keychain, never in plaintext

## Tech Stack

- Swift + SwiftUI (macOS 13+)
- ScreenCaptureKit for system audio capture
- AVAudioEngine for microphone capture
- whisper.cpp with Metal backend for local transcription
- Claude API (claude-haiku-4-5) for optional summarization

## License

MIT
