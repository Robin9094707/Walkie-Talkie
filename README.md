# TogetherRadio

Privater Walkie-Talkie-Kanal für zwei iPhones. Native SwiftUI Liquid Glass (iOS 26+), gebaut mit Xcode 27. Kein spezielles PushToTalk-Entitlement, keine APNs-Konfiguration. Der Server leitet nur Live-Audio weiter und speichert keine Aufzeichnungen.

## IPA

[GitHub Actions](https://github.com/Robin9094707/Walkie-Talkie/actions) → erfolgreicher Build → Artifact **TogetherRadio-IPA** herunterladen. ZIP entpacken. Die IPA ist **unsigniert** und muss mit einem eigenen gültigen Sideload-Profil signiert werden.

## Server einrichten

Python 3.10+; einzige Serverdatei: server.py. Empfohlen ist eine virtuelle Python-Umgebung.

    python -m pip install 'websockets>=15,<17'

Für ein vertrauenswürdiges lokales Testnetz (unverschlüsselt, keine Internet-Portfreigabe):

    python server.py --host 0.0.0.0 --port 8765 --allow-insecure-lan

Der Server zeigt einen zufälligen Kopplungsschlüssel an. Für einen festen Schlüssel die Umgebungsvariable RADIO_TOKEN setzen (mindestens 16 Zeichen, besser zufällig 32+). Nicht öffentlich teilen.

Für den Internetbetrieb TLS mit einem gültigen Zertifikat verwenden, beispielsweise:

    python server.py --host 0.0.0.0 --port 8765 --cert fullchain.pem --key privkey.pem

Alternativ TLS-Reverse-Proxy mit WebSocket-Unterstützung auf den standardmäßig nur lokal gebundenen Server. Firewall und DNS entsprechend konfigurieren. Der Client muss dem Zertifikat vertrauen. TLS verschlüsselt die Verbindung zum Server, **keine Ende-zu-Ende-Verschlüsselung**: Der Server verarbeitet PCM-Audio.

## iPhone-Kopplung

1. IPA auf beiden Geräten installieren, App öffnen.
2. Einrichtung: eigener Name, gleiche Serveradresse (z. B. wss://radio.example.org:8765) und identischer Kopplungsschlüssel.
3. Nur im lokalen Testnetz: ws://192.168.x.x:8765 und den Testnetz-Schalter aktivieren.
4. Speichern & verbinden, Mikrofon und ggf. lokales Netzwerk erlauben.
5. Funk öffnen, Sprechtaste halten. Ein Teilnehmer kann zur gleichen Zeit sprechen.
6. Funkkanal verlassen, um Mikrofon und Verbindung zu beenden.

## Grenzen / Testplan

- iOS Audio-Hintergrundmodus mit aktiver, manuell gestarteter Audio-Sitzung. Kein spezielles PTT-Entitlement, kein CallKit und keine Push-Wakeups. Kein Silent-Audio-Hack.
- Das Mikrofon ist während der aktiven Sitzung lokal vorbereitet; Frames werden nur bei erteilter Sendefreigabe und gedrückter Taste übertragen.
- Automatischer Reconnect im Vordergrund. Hintergrundbetrieb bei Stille, Netzwechseln, Sperre oder Anrufen ist nicht garantiert. Nach Force-Quit oder Neustart manuell öffnen.
- Kein garantierter Empfang bei gesperrtem Display nach längerer Pause; Test auf zwei echten iPhones erforderlich.
- Testen: zwei Geräte, beide Richtungen, simultanes Sprechen, Sperrbildschirm nach 1/5/30/120 Minuten, Wechsel WLAN/LTE, Telefonanruf, Bluetooth-Routen, Stummschaltung, Verbindungsabbruch.
- Kein Nachrichtenarchiv, kein Bluetooth-PTT-Taster, keine native System-PTT-Oberfläche in dieser ersten Version.
- Der Testserver-Modus über ws ist unverschlüsselt und darf nicht im Internet eingesetzt werden.

## Entwicklung

    brew install xcodegen
    xcodegen generate
    open TogetherRadio.xcodeproj

Für lokale signierte Builds eigene Team-ID und Signierung in Xcode setzen. Der CI-Build erzeugt absichtlich eine unsignierte IPA.
