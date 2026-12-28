import AppKit

/// Avvisi sul telefono con ntfy (https://ntfy.sh): si manda un messaggio a un "argomento"
/// e chi lo segue dall'app riceve la notifica. Chi conosce l'argomento legge i messaggi,
/// quindi il nome è casuale e, se non lo si chiede, il testo dei comandi non parte.
enum Push {
    static func newTopic() -> String {
        let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return "notchterm-" + String((0..<20).map { _ in alphabet.randomElement()! })
    }

    static func isValid(topic: String) -> Bool {
        !topic.isEmpty && topic.count <= 64 && topic.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    static func request(_ c: Config.Push, title: String, message: String, failed: Bool) -> URLRequest? {
        guard isValid(topic: c.topic), let url = URL(string: c.server), let scheme = url.scheme, ["https", "http"].contains(scheme) else { return nil }
        var r = URLRequest(url: url, timeoutInterval: 15)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: [
            "topic": c.topic, "title": title, "message": message,
            "priority": failed ? 4 : 3, "tags": [failed ? "x" : "white_check_mark"]] as [String: Any])
        return r
    }

    /// Spedisce; `done` riceve l'errore da mostrare, o nil se è andata.
    static func send(_ c: Config.Push, title: String, message: String, failed: Bool, done: ((String?) -> Void)? = nil) {
        guard let r = request(c, title: title, message: message, failed: failed) else {
            done?("Argomento o indirizzo non validi.")
            return
        }
        URLSession.shared.dataTask(with: r) { _, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let problem = error?.localizedDescription ?? (code == 200 ? nil : "Il server ha risposto \(code).")
            if let problem { NSLog("NotchTerm: avviso non inviato: \(problem)") }
            DispatchQueue.main.async { done?(problem) }
        }.resume()
    }

    /// L'utente non è al Mac: schermo bloccato, o nessun tasto o movimento da un po'.
    static func isAway(minutes: Double) -> Bool {
        if let s = CGSessionCopyCurrentDictionary() as? [String: Any], s["CGSSessionScreenIsLocked"] as? Bool == true { return true }
        guard let any = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) >= minutes * 60
    }
}
