import SwiftUI

@main struct TogetherRadioApp: App {
    @StateObject private var radio = Radio()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            RootView(radio:radio)
                .onChange(of:phase) { _, new in radio.scene(new == .active) }
        }
    }
}

struct RootView: View {
    @ObservedObject var radio: Radio
    @State private var tab = 0
    var body: some View {
        TabView(selection:$tab) {
            NavigationStack {
                RadioScreen(radio:radio, setup:{ tab = 2 })
                    .navigationTitle("TogetherRadio")
                    .navigationBarTitleDisplayMode(.inline)
            }.tabItem { Label("Funk",systemImage:"waveform") }.tag(0)
            NavigationStack {
                List {
                    Section("Diese Sitzung") {
                        if radio.activity.isEmpty { Text("Noch keine Ereignisse").foregroundStyle(.secondary) }
                        ForEach(Array(radio.activity.enumerated()),id:\.offset) { _,item in
                            Label(item,systemImage:"clock").font(.subheadline)
                        }
                    }
                }.navigationTitle("Aktivität")
            }.tabItem { Label("Aktivität",systemImage:"clock.arrow.circlepath") }.tag(1)
            NavigationStack { SettingsScreen(radio:radio) }
                .tabItem { Label("Einrichtung",systemImage:"slider.horizontal.3") }.tag(2)
        }.tint(.indigo)
    }
}

struct RadioScreen: View {
    @ObservedObject var radio: Radio
    var setup: () -> Void
    @Environment(\.colorScheme) var scheme
    var color: Color { radio.speaking ? .orange : radio.receiving ? .green : .indigo }
    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing:24) {
                    HStack(spacing:14) {
                        Image(systemName:"heart.circle.fill")
                            .font(.system(size:44)).foregroundStyle(.pink.gradient)
                            .symbolRenderingMode(.hierarchical)
                        VStack(alignment:.leading,spacing:4) {
                            Text(radio.partner.isEmpty ? "Privater Funkkanal" : radio.partner)
                                .font(.title3.bold())
                            Label(radio.partner.isEmpty ? "Partner offline" : "Partner online",systemImage:"circle.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(radio.partner.isEmpty ? Color.secondary : Color.green)
                        }
                        Spacer()
                        Image(systemName:radio.connected ? "wifi" : "wifi.slash")
                            .font(.title2).foregroundStyle(radio.connected ? Color.green : Color.secondary)
                    }.padding(18).glassEffect(.regular,in:RoundedRectangle(cornerRadius:28))
                    VStack(spacing:8) {
                        Text(radio.speaking ? "ON AIR" : radio.receiving ? "EMPFANG" : "TOGETHER")
                            .font(.caption.bold()).tracking(5).foregroundStyle(color)
                        Text(radio.status).font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                    }
                    ZStack {
                        ForEach(0..<3) { i in
                            Circle().strokeBorder(color.opacity(0.10+Double(i)*0.07),lineWidth:1)
                                .frame(width:CGFloat(264-i*24),height:CGFloat(264-i*24))
                        }
                        VStack(spacing:12) {
                            Image(systemName:radio.speaking ? "mic.fill" : radio.receiving ? "waveform" : "mic")
                                .font(.system(size:54,weight:.medium))
                                .symbolEffect(.pulse,isActive:radio.speaking || radio.receiving)
                            Text(radio.speaking ? "SENDEN" : radio.receiving ? "HÖREN" : "SPRECHEN")
                                .font(.headline.weight(.heavy)).tracking(2)
                            Text("Gedrückt halten").font(.caption)
                        }
                        .foregroundStyle(color)
                        .frame(width:208,height:208)
                        .glassEffect(.regular.tint(color.opacity(0.20)).interactive(),in:Circle())
                        .scaleEffect(radio.pressed ? 0.96 : 1)
                        .contentShape(Circle())
                        .gesture(DragGesture(minimumDistance:0).onChanged { _ in radio.press() }.onEnded { _ in radio.release() })
                        .accessibilityLabel("Sprechtaste")
                        .accessibilityHint("Doppeltippen zum Ein- oder Ausschalten des Sendens")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { if radio.pressed { radio.release() } else { radio.press() } }
                    }.animation(.spring(response:0.3,dampingFraction:0.7),value:radio.pressed)
                    HStack(spacing:4) {
                        ForEach(0..<21) { i in
                            Capsule().fill(color.opacity(0.65))
                                .frame(width:4,height:radio.speaking || radio.receiving ? CGFloat(8+(i*17)%30) : 5)
                        }
                    }.frame(height:38).animation(.easeInOut(duration:0.2),value:radio.speaking || radio.receiving)
                    Text(radio.connected ? "Aktiver Audio-Kanal · nur bei Sprechtaste wird Audio gesendet" : "Verbinde beide iPhones mit deinem eigenen Server.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    if radio.connected || radio.connecting {
                        Button(role:.destructive) { radio.disconnect() } label: { Label("Funkkanal verlassen",systemImage:"phone.down") }
                            .buttonStyle(.glass)
                    } else {
                        Button { if radio.address.isEmpty || radio.key.isEmpty || radio.name.isEmpty { setup() } else { radio.connect() } } label: {
                            Label("Funkkanal öffnen",systemImage:"antenna.radiowaves.left.and.right")
                                .font(.headline).frame(maxWidth:.infinity)
                        }.buttonStyle(.glassProminent).controlSize(.large)
                    }
                }.padding(24).frame(minHeight:geo.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .background {
            ZStack {
                Color(uiColor:.systemGroupedBackground)
                RadialGradient(colors:[color.opacity(scheme == .dark ? 0.28 : 0.15),.clear],center:.center,startRadius:20,endRadius:340)
                RadialGradient(colors:[Color.pink.opacity(0.12),.clear],center:.topTrailing,startRadius:10,endRadius:300)
            }.ignoresSafeArea()
        }
        .onDisappear { radio.release() }
    }
}

struct SettingsScreen: View {
    @ObservedObject var radio: Radio
    @State private var reveal = false
    var body: some View {
        Form {
            Section {
                TextField("Dein Anzeigename",text:$radio.name)
                TextField("wss://radio.example.org:8765",text:$radio.address)
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                HStack {
                    Group {
                        if reveal { TextField("Kopplungsschlüssel",text:$radio.key) }
                        else { SecureField("Kopplungsschlüssel",text:$radio.key) }
                    }.textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button { reveal.toggle() } label: { Image(systemName:reveal ? "eye.slash" : "eye") }.buttonStyle(.borderless)
                }
                Toggle("Unsicheres ws:// (nur Testnetz)",isOn:$radio.localTest)
                Button { radio.save(); radio.connect() } label: { Label("Speichern & verbinden",systemImage:"link") }
                    .disabled(radio.connected || radio.connecting)
                if radio.connected || radio.connecting { Button("Trennen",role:.destructive) { radio.disconnect() } }
                Text(radio.status).font(.footnote).foregroundStyle(.secondary)
            } header: { Text("Server & Kopplung") } footer: {
                Text("Gleiche Serveradresse und denselben Schlüssel auf beiden Geräten eingeben. Für Internetbetrieb TLS (wss://) verwenden. Der Schlüssel bleibt im Schlüsselbund.")
            }
            Section("Audio") {
                Toggle("Display während Funk offen halten",isOn:$radio.keepAwake)
                    .onChange(of:radio.keepAwake) { _,_ in radio.updateIdleTimer() }
                Label("Halbduplex · eine Person spricht",systemImage:"waveform")
                Label("16 kHz PCM · keine Server-Aufzeichnung",systemImage:"lock.shield")
            }
            Section("Hintergrundbetrieb") {
                Text("Bei geöffneter Sprachsitzung kann iOS Audio im Hintergrund zulassen. Empfang nach längerer Stille oder nach Beenden der App ist nicht garantiert. Das Mikrofon wird für die Sitzung vorbereitet; übertragen wird nur beim Senden.")
                    .font(.footnote)
            }
            Section("Über TogetherRadio") {
                LabeledContent("Version",value:"1.0.0")
                LabeledContent("Design",value:"Native Liquid Glass")
                Link("GitHub",destination:URL(string:"https://github.com/Robin9094707/Walkie-Talkie")!)
            }
        }.navigationTitle("Einrichtung")
    }
}
