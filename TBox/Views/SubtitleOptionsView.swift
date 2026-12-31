import SwiftUI

struct SubtitleOptionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var language: String
    @Binding var size: Double
    @Binding var opacity: Double
    @Binding var color: String
    @Binding var position: String
    @Binding var delay: Double

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(subtitleL("Idioma preferido"), selection: $language) {
                        Text(subtitleL("Sin preferencia")).tag("")
                        ForEach(SubtitleFiles.languageCodes, id: \.self) { code in
                            Text(verbatim: SubtitleFiles.languageName(code)).tag(code)
                        }
                    }
                    Text(subtitleL("Se aplica al abrir el siguiente video, si existe una pista de ese idioma."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section(subtitleL("Apariencia")) {
                    VStack(alignment: .leading) {
                        LabeledContent(subtitleL("Tamaño de letra"), value: "\(Int(size)) pt")
                        Slider(value: $size, in: 14...40, step: 1)
                    }
                    VStack(alignment: .leading) {
                        LabeledContent(subtitleL("Fondo"), value: "\(Int(opacity * 100))%")
                        Slider(value: $opacity, in: 0...1, step: 0.1)
                    }
                    Picker(subtitleL("Color"), selection: $color) {
                        Text(subtitleL("Blanco")).tag("white")
                        Text(subtitleL("Amarillo")).tag("yellow")
                    }
                    Picker(subtitleL("Posición"), selection: $position) {
                        Text(subtitleL("Abajo")).tag("bottom")
                        Text(subtitleL("Arriba")).tag("top")
                    }
                    HStack {
                        Spacer()
                        Text(subtitleL("Vista previa de subtítulos"))
                            .font(.system(size: CGFloat(size), weight: .semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(color == "yellow" ? Color.yellow : Color.white)
                            .padding(6)
                            .background(Color.black.opacity(max(0.2, opacity)), in: RoundedRectangle(cornerRadius: 5))
                        Spacer()
                    }
                    .listRowBackground(Color.gray.opacity(0.35))
                }
                Section {
                    LabeledContent(subtitleL("Desfase"), value: String(format: "%+.2f s", delay))
                    Slider(value: $delay, in: -10...10, step: 0.25)
                    HStack {
                        Button("-0.25 s") { delay = max(-10, delay - 0.25) }.buttonStyle(.bordered)
                        Spacer()
                        Button("0 s") { delay = 0 }.buttonStyle(.bordered)
                        Spacer()
                        Button("+0.25 s") { delay = min(10, delay + 0.25) }.buttonStyle(.bordered)
                    }
                } header: {
                    Text(subtitleL("Sincronización"))
                } footer: {
                    Text(subtitleL("Un valor positivo retrasa los subtítulos. El estilo y el desfase pueden no aplicarse a AirPlay o a la imagen flotante nativa."))
                }
                Button(subtitleL("Restablecer ajustes")) {
                    language = ""; size = 21; opacity = 0.35; color = "white"; position = "bottom"; delay = 0
                }
            }
            .navigationTitle(subtitleL("Ajustes de subtítulos"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L("Listo")) { dismiss() } } }
        }
    }
}

struct OnlineSubtitleView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var language: String
    @State private var apiKey = ""
    @State private var username = ""
    @State private var password = ""
    @State private var client: OpenSubtitleClient?
    @State private var connectedKey = ""
    @State private var connectedUser = ""
    @State private var results: [OnlineSubtitle] = []
    @State private var searched = false
    @State private var busy = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    let onPick: @MainActor (Data, String, String?) async throws -> Void

    init(videoName: String, preferredLanguage: String,
         onPick: @escaping @MainActor (Data, String, String?) async throws -> Void) {
        _query = State(initialValue: SubtitleFiles.searchTitle(videoName))
        _language = State(initialValue: SubtitleFiles.languageCodes.contains(preferredLanguage) ? preferredLanguage : "")
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(subtitleL("Clave API de OpenSubtitles"), text: $apiKey)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField(subtitleL("Usuario (opcional)"), text: $username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(subtitleL("Contraseña (opcional)"), text: $password)
                    Link(subtitleL("Crear una clave API"), destination: URL(string: "https://www.opensubtitles.com/")!)
                } footer: {
                    Text(subtitleL("La búsqueda envía el título y el idioma a OpenSubtitles.com. Las credenciales solo se usan durante esta pantalla; no se envía tu clave de TorBox. Las descargas están sujetas a los límites del proveedor."))
                }
                Section {
                    TextField(subtitleL("Título de búsqueda"), text: $query)
                    Picker(subtitleL("Idioma"), selection: $language) {
                        Text(subtitleL("Todos los idiomas")).tag("")
                        ForEach(SubtitleFiles.languageCodes, id: \.self) { code in
                            Text(verbatim: SubtitleFiles.languageName(code)).tag(code)
                        }
                    }
                    Button { search() } label: { Label(subtitleL("Buscar subtítulos"), systemImage: "magnifyingglass") }
                        .disabled(busy || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                  query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if busy { ProgressView() }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
                if searched && results.isEmpty && !busy && error == nil {
                    Text(subtitleL("No se encontraron subtítulos")).foregroundStyle(.secondary)
                }
                if !results.isEmpty {
                    Section(subtitleL("Resultados")) {
                        ForEach(results) { result in
                            Button { download(result) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: result.fileName).foregroundStyle(.primary)
                                    Text(verbatim: SubtitleFiles.languageName(result.language) + (result.hearingImpaired ? " · SDH" : ""))
                                        .font(.caption).foregroundStyle(.secondary)
                                    if !result.release.isEmpty {
                                        Text(verbatim: result.release).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(busy)
                        }
                    }
                }
            }
            .navigationTitle(subtitleL("Subtítulos en línea"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(L("Cerrar")) { dismiss() } } }
            .onDisappear {
                task?.cancel()
                apiKey = ""; username = ""; password = ""; client = nil; connectedKey = ""; connectedUser = ""
            }
        }
    }

    private func search() {
        task?.cancel()
        busy = true; error = nil; searched = false; results = []
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = password
        let title = query
        let code = language
        let existing = key == connectedKey && user == connectedUser && secret.isEmpty ? client : nil
        client = nil
        task = Task { @MainActor in
            defer { busy = false; password = "" }
            do {
                var connection = existing ?? OpenSubtitleClient(apiKey: key)
                if existing == nil, !secret.isEmpty || !user.isEmpty {
                    connection = try await connection.login(username: user, password: secret)
                }
                let found = try await connection.search(query: title, language: code)
                try Task.checkCancellation()
                client = connection
                connectedKey = key; connectedUser = user
                results = found
                searched = true
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func download(_ result: OnlineSubtitle) {
        guard let client else { return }
        busy = true; error = nil
        task = Task { @MainActor in
            defer { busy = false }
            do {
                let data = try await client.download(result)
                try Task.checkCancellation()
                // The provider was asked to return SRT regardless of the original extension.
                let name = (result.fileName as NSString).deletingPathExtension + ".srt"
                try await onPick(data, name, result.language == "und" ? nil : result.language)
                try Task.checkCancellation()
                dismiss()
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
