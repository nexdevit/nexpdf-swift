#if os(iOS)
import Foundation

/// Same strings as the Android demo (Strings.swift is generated from it) plus a few iOS ones.
enum L10n {
    static let systemLanguage: String = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"

    /// Current language (en, pt, es or one added by the configuration).
    private(set) static var language = systemLanguage
    private(set) static var table: [String: String] = build(column(for: systemLanguage))
    /// Strings from the configuration for the current language (win over the table).
    private(set) static var overrides: [String: String] = [:]

    private static func column(for lang: String) -> Int { lang == "pt" ? 2 : lang == "es" ? 3 : 1 }

    private static func build(_ column: Int) -> [String: String] {
        var m: [String: String] = [:]
        for r in I18N_ROWS + EXTRA_ROWS {
            let v = column == 2 ? r.2 : column == 3 ? r.3 : r.1
            // Android %s → Foundation %@.
            m[r.0] = v.replacingOccurrences(of: "%s", with: "%@").replacingOccurrences(of: "\\n", with: "\n")
        }
        return m
    }

    /// Applies globalConfig.language / strings / languages. Extra languages fall back to English.
    static func configure(language want: String?, strings: [String: [String: String]]?, languages: [String: NexPdfUIConfiguration.Language]?) {
        var lang = (want == nil || want == "system") ? systemLanguage : want!
        let builtIn = ["en", "pt", "es"]
        if !builtIn.contains(lang) && languages?[lang] == nil { lang = builtIn.contains(systemLanguage) ? systemLanguage : "en" }
        language = lang
        table = build(column(for: lang))
        var o = languages?[lang]?.strings ?? [:]
        for (k, v) in strings?[lang] ?? [:] { o[k] = v }
        overrides = o.mapValues { $0.replacingOccurrences(of: "%s", with: "%@") }
    }
}

func t(_ key: String) -> String { L10n.overrides[key] ?? L10n.table[key] ?? key }
func t(_ key: String, _ args: CVarArg...) -> String { String(format: t(key), arguments: args) }

let EXTRA_ROWS: [(String, String, String, String)] = [
    ("share", "Share", "Partilhar", "Compartir"),
    ("close", "Close", "Fechar", "Cerrar"),
    ("open_sample", "Open the sample", "Abrir o exemplo", "Abrir el ejemplo"),
    ("no_document", "No document open", "Nenhum documento aberto", "Ningún documento abierto"),
    ("two_fingers", "Use two fingers to scroll while a tool is active", "Use dois dedos para deslocar enquanto uma ferramenta está ativa", "Use dos dedos para desplazarse mientras una herramienta está activa"),
    ("page_of", "%d of %d", "%d de %d", "%d de %d"),
    ("results", "%d results", "%d resultados", "%d resultados"),
    ("no_results", "No results", "Sem resultados", "Sin resultados"),
    ("contents", "Contents", "Conteúdo", "Contenido"),
    ("rename", "Rename", "Mudar o nome", "Renombrar"),
    ("license_state", "License", "Licença", "Licencia"),
    ("export_json", "Export form data (JSON)", "Exportar dados do formulário (JSON)", "Exportar datos del formulario (JSON)"),
    ("forms_data", "Form data", "Dados do formulário", "Datos del formulario"),
    ("extract", "Extract", "Extrair", "Extraer"),
    ("move_up", "Move up", "Mover para cima", "Subir"),
    ("move_down", "Move down", "Mover para baixo", "Bajar"),
    ("measure_distance_short", "Distance", "Distância", "Distancia"),
    ("measure_area_short", "Area", "Área", "Área"),
    ("sig_add", "Add signature", "Adicionar assinatura", "Añadir firma"),
    ("sig_tab_draw", "Draw", "Desenhar", "Dibujar"),
    ("sig_tab_image", "Image", "Imagem", "Imagen"),
    ("sig_tab_type", "Type", "Escrever", "Escribir"),
    ("sig_type_hint", "Type your name", "Escreva o seu nome", "Escribe tu nombre"),
    ("sig_pick_image", "Choose a picture of your signature", "Escolha uma imagem da sua assinatura", "Elige una imagen de tu firma"),
    ("sig_choose_photo", "Photos", "Fotografias", "Fotos"),
    ("sig_choose_file", "Files", "Ficheiros", "Archivos"),
    ("sig_remove_white", "Remove white background", "Remover o fundo branco", "Quitar el fondo blanco"),
]

#endif
