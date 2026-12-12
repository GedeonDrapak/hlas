import AVFoundation
import HlasCore
import SwiftUI

@main struct HlasPhone: App {
  var body: some Scene { WindowGroup { PhoneView() } }
}

struct PhoneView: View {
  @StateObject private var model = Dictation()
  @AppStorage("mode") private var mode = "local"
  @AppStorage("lang") private var language = "cs-CZ"
  @AppStorage("words") private var words = ""
  @State private var key = ""
  @State private var feedback = ""
  @State private var trial = false
  @State private var settings = false
  @Environment(\.scenePhase) private var phase
  private let green = Color(red: 0.08, green: 0.9, blue: 0.56)
  private let ink = Color(white: 0.065)
  private var label: String {
    mode == "local" ? "Na iPhonu" : mode == "cloud" ? "Hlas Cloud" : "Gemini"
  }
  var body: some View {
    NavigationStack {
      VStack(spacing: 18) {
        HStack {
          HlasMark().fill(green).frame(width: 19, height: 26)
          Text("HLAS").font(.custom("Satoshi-Bold", size: 23)).tracking(4)
          Spacer()
          Button {
            settings = true
          } label: {
            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
          }.accessibilityLabel("Nastavení")
            .disabled(model.busy || model.recording)
        }
        HStack {
          Label(label, systemImage: mode == "local" ? "lock" : "cloud")
          Spacer()
          Text(language.prefix(2).uppercased())
        }.font(.subheadline).foregroundStyle(.secondary)
        if model.text.isEmpty {
          Spacer()
          Image(systemName: "waveform").font(.system(size: 48)).foregroundStyle(green)
          Text(model.recording ? "Poslouchám" : "Řekni to po svém.").font(
            .custom("Satoshi-Bold", size: 29))
          if !model.recording && model.pending.isEmpty {
            Text("Klepni na mikrofon. Dalším klepnutím dokončíš diktát.").multilineTextAlignment(
              .center
            ).foregroundStyle(.secondary)
          }
          Spacer()
        } else {
          ScrollView {
            Text(model.text).font(.custom("Satoshi-Regular", size: 22)).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          HStack(spacing: 23) {
            Button("Kopírovat") {
              UIPasteboard.general.string = model.text
              model.note = "Zkopírováno."
            }
            ShareLink(item: model.text) { Image(systemName: "square.and.arrow.up") }
            Button("Smazat") {
              model.text = ""
              model.note = ""
            }
          }
        }
        Text(model.note).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        if !model.pending.isEmpty {
          HStack {
            Button("Přepsat znovu") { send() }.disabled(model.busy)
            Button("Zahodit") { model.discard() }
          }.buttonStyle(.bordered)
        } else {
          Button {
            if model.recording {
              model.stop()
            } else if mode != "local" && KeychainStore.string(for: mode)?.isEmpty != false {
              settings = true
            } else {
              Task { await model.start() }
            }
          } label: {
            Image(systemName: model.recording ? "stop.fill" : "mic.fill")
              .font(.system(size: 32)).foregroundStyle(ink).frame(width: 84, height: 84)
              .background(green, in: Circle())
          }.disabled(model.busy).accessibilityLabel(model.recording ? "Zastavit" : "Diktovat")
        }
        if mode == "local" && !model.recording && model.pending.isEmpty {
          Button("Mám vlastní klíč Gemini") {
            mode = "gemini"
            settings = true
          }.font(.subheadline.weight(.medium))
          Button("Vyzkoušet Hlas Cloud na 5 dní") {
            mode = "cloud"
            settings = true
          }.font(.footnote)
        }
      }.padding(24).background(ink.ignoresSafeArea())
        .navigationDestination(isPresented: $settings) { options }
    }.tint(green).preferredColorScheme(.dark)
      .onAppear {
        let owner = model
        owner.onReady = { [weak owner] in
          guard let model = owner else { return }
          let d = UserDefaults.standard
          model.transcribe(
            mode: d.string(forKey: "mode") ?? "local",
            language: d.string(forKey: "lang") ?? "cs-CZ", words: d.string(forKey: "words") ?? "")
        }
      }
      .onChange(of: phase) { if phase == .background { model.stop(keepForReview: true) } }
      .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification))
    { _ in model.stop(keepForReview: true) }
  }
  func send() { model.transcribe(mode: mode, language: language, words: words) }
  var options: some View {
    Form {
      Section("Přepis") {
        Picker("Režim", selection: $mode) {
          Text("iPhone").tag("local")
          Text("Cloud").tag("cloud")
          Text("Gemini").tag("gemini")
        }.pickerStyle(.segmented).disabled(trial)
        Picker("Jazyk", selection: $language) {
          Text("Čeština").tag("cs-CZ")
          Text("Slovenčina").tag("sk-SK")
          Text("English").tag("en-US")
        }
        if mode == "local" {
          Text("Rozpoznávání Apple pouze na zařízení. Dostupnost závisí na jazyku a iPhonu.")
        } else {
          Text(
            mode == "cloud"
              ? "Zvuk přes Hlas Cloud přepíše Google, záložně Groq. Použij stejnou licenci jako na počítači."
              : "Vlastní klíč Gemini funguje i v Hlas Free. Zvuk jde přímo Googlu, který může účtovat použití API.")
          SecureField(mode == "cloud" ? "Licenční klíč" : "Gemini API klíč", text: $key)
            .accessibilityIdentifier(mode == "cloud" ? "CloudKey" : "GeminiKey")
            .textInputAutocapitalization(.never).autocorrectionDisabled().disabled(trial)
          Button("Uložit do Klíčenky") { save(key) }.disabled(trial)
          if mode == "cloud" && key.isEmpty && KeychainStore.string(for: mode) == nil {
            Button("5 dní zdarma bez karty · 30 min denně") {
              trial = true
              Task {
                let result = await HlasCloud.startTrial()
                trial = false
                switch result {
                case .started(let issued): save(issued)
                case .ended: feedback = "Zkouška skončila. Lokální režim je dál zdarma."
                case .refused(let text): feedback = text
                }
              }
            }.disabled(trial)
          }
          Text(feedback).font(.caption)
        }
      }
      Section("Slovník") {
        TextEditor(text: $words).frame(minHeight: 88)
        Text("Jeden výraz na řádek. Při cloudovém přepisu se výrazy posílají s nahrávkou.").font(
          .caption)
      }
    }.navigationBarBackButtonHidden(trial).navigationTitle("Nastavení").onAppear { load() }
      .onChange(of: mode) { load() }
  }
  func load() {
    key = KeychainStore.string(for: mode) ?? ""
    feedback = ""
  }
  func save(_ input: String) {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard mode == "gemini" || mode == "cloud" else { return }
    if mode == "cloud", !value.isEmpty, HlasCloud.normalize(value) == nil {
      feedback = "Zkontroluj formát licence."
      return
    }
    guard KeychainStore.set(mode == "cloud" ? HlasCloud.normalize(value) ?? "" : value, for: mode)
    else {
      feedback = "Klíč se nepodařilo uložit."
      return
    }
    key = value
    feedback = value.isEmpty ? "Klíč smazán." : "Uloženo."
  }
}
