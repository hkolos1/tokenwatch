import Foundation

// MARK: - Language

/// "system" | "en" | "bs". System means Bosnian on a Bosnian Mac, English everywhere else.
var lang: String {
    let s = UserDefaults.standard.string(forKey: "language") ?? "system"
    if s != "system" { return s }
    return Locale.preferredLanguages.first?.lowercased().hasPrefix("bs") == true ? "bs" : "en"
}

/// UI text: the English source string is the key. Missing Bosnian entries fall back to English.
func L(_ s: String) -> String { lang == "bs" ? bs[s] ?? s : s }
func L(_ s: String, _ args: CVarArg...) -> String { String(format: L(s), arguments: args) }
var uiLocale: Locale { Locale(identifier: lang == "bs" ? "bs_BA" : "en_GB") }

let bs: [String: String] = [
    // time
    "just now": "upravo", "%d min ago": "prije %d min", "%d h ago": "prije %d h", "%d d ago": "prije %d d",
    "offline": "offline",
    // limits
    "No Claude Code login found in Keychain": "Nema Claude Code prijave u Keychainu",
    "Token expired, open Claude Code (%@) once": "Token istekao, otvori Claude Code (%@)",
    "HTTP error %d": "HTTP greška %d", "Rate limited, retrying in %@": "Previše zahtjeva, ponovo za %@", "Extra usage spent: %@": "Dodatna potrošnja: %@",
    "SYNCING": "UČITAVA", "WEEK": "SEDMICA", "5H": "5H",
    "reset": "resetovano", "resets %@": "reset %@", "resets in %@": "reset za %@",
    "pace: warming up": "tempo: tek počinje", "limit hit %@": "limit pun %@", "~%d%% by reset": "~%d%% do reseta",
    // panel
    "API VALUE · TODAY": "API IZNOS · DANAS", "SCANNING LOGS": "ČITAM LOGOVE", "LAST 14 DAYS": "ZADNJIH 14 DANA",
    "PROJECTS · 30D": "PROJEKTI · 30D", "MODELS · 30D": "MODELI · 30D", "all": "svi",
    "Export CSV": "Izvoz u CSV", "30 days by day, account, project and model": "30 dana po danu, nalogu, projektu i modelu",
    "Export": "Izvezi",
    // wrapped
    "WRAPPED": "PREGLED GODINE", "LOCAL · PRIVATE": "LOKALNO · PRIVATNO", "API VALUE": "API IZNOS", "%@ tokens": "%@ tokena",
    "LONGEST STREAK": "NAJDUŽI NIZ", "BUSIEST DAY": "NAJJAČI DAN", "PEAK HOUR": "NAJAKTIVNIJI SAT", "top model %@": "top model %@",
    "ACHIEVEMENTS · %d/%d": "DOSTIGNUĆA · %d/%d", "Year in review": "Pregled godine", "Create": "Napravi",
    "Wrapped card with streaks and %d/%d achievements": "Kartica godine sa nizovima i %d/%d dostignuća",
    "Your year in review": "Tvoj pregled godine", "TokenWatch %@ · built %@ · open the project page": "TokenWatch %@ · build %@ · otvori stranicu projekta",
    "Cache expired · %@ · next reply ≈ %@": "Cache istekao · %@ · sljedeći odgovor ≈ %@", "cache expired · next ≈ %@": "cache istekao · sljedeći ≈ %@",
    "Idle past the prompt cache lifetime: the next reply re-writes the whole context. /compact or a new session is cheaper for a long one.": "Sesija miruje duže od trajanja cache-a: sljedeći odgovor ponovo upisuje cijeli kontekst. Za dugu sesiju je /compact ili nova sesija jeftinija.", "Claude Code limits and spend, from the notch": "Claude Code limiti i potrošnja, iz notcha", "Achievement unlocked · %@": "Novo dostignuće · %@",
    "%d-day streak · longest %d": "Niz od %d dana · najduži %d",
    "On a roll": "U zaletu", "Unstoppable": "Nezaustavljiv", "Night owl": "Noćna ptica", "Early bird": "Rani uranilac",
    "Marathon": "Maraton", "Weekend warrior": "Vikend ratnik", "Model mixer": "Mikser modela", "Big day": "Veliki dan",
    "Token tsunami": "Tsunami tokena", "Centurion": "Stotka", "Standup line": "Standup linija",
    "Panel button that copies yesterday's summary": "Dugme u panelu kopira jučerašnji rezime",
    "Copy standup line": "Kopiraj standup liniju", "Yesterday": "Juče",
    "%@ with Claude Code: %@ on %@, %@ API value": "%@ sa Claude Codeom: %@ na %@, %@ API vrijednosti",
    ", weekly limit at %d%%": ", sedmični limit %d%%", "Quiet during Focus": "Tiho tokom Focusa",
    "No notch strips while Focus or Do Not Disturb is on": "Bez traka iz notcha dok je Focus ili Ne uznemiravaj uključen",
    "Allow Focus status in System Settings ↗": "Dozvoli Focus status u System Settings ↗",
    // onboarding
    "Step %d of 3": "Korak %d od 3", "Back": "Nazad", "Next": "Dalje", "Start": "Kreni", "Welcome tour": "Uvod",
    "Your Claude limits, in the notch.": "Tvoji Claude limiti, u notchu.",
    "Hover the notch": "Pređi mišem preko notcha",
    "The island opens below the menu bar. Move away and it tucks back in.": "Island se otvori ispod trake menija. Skloni miš i vrati se.",
    "⌥⌘T keeps it open": "⌥⌘T ga drži otvorenim",
    "Press again, or move the mouse in and out, to close it.": "Pritisni ponovo, ili uđi i izađi mišem, da ga zatvoriš.",
    "Live, local, private": "Uživo, lokalno, privatno",
    "Limits come from Anthropic, costs from your local Claude Code logs. Nothing else leaves your Mac.": "Limiti dolaze od Anthropica, troškovi iz lokalnih Claude Code logova. Ništa drugo ne napušta tvoj Mac.",
    "Accounts found": "Pronađeni nalozi", "No Claude Code login yet": "Još nema Claude Code prijave",
    "Run claude and /login, TokenWatch picks it up within a minute.": "Pokreni claude i /login, TokenWatch ga nađe za minutu.",
    "More accounts?": "Još naloga?",
    "Each one is a Claude Code profile. Log in once with it and it shows up as a tab:": "Svaki je zaseban Claude Code profil. Prijavi se jednom i pojavi se kao tab:",
    "Copy": "Kopiraj", "Copied": "Kopirano", "# then run claude-work and /login once": "# zatim pokreni claude-work i jednom /login", "A few extras": "Par dodataka", "Allow": "Dozvoli", "Open": "Otvori",
    "Everything here lives in Settings too: open TokenWatch from Finder.": "Sve ovo je i u Postavkama: otvori TokenWatch iz Findera.",
    "TokenWatch lives here · hover to open": "TokenWatch je ovdje · pređi mišem da otvoriš", "Keyboard shortcut": "Prečica",
    "⌥⌘T opens the panel and keeps it open": "⌥⌘T otvara panel i drži ga otvorenim",
    "TODAY · BY HOUR": "DANAS · PO SATIMA", "WHEN YOU WORK · 30D": "KAD RADIŠ · 30D",
    "Activity timeline": "Aktivnost", "Today by hour and a 30-day heatmap": "Danas po satima i heatmap za 30 dana",
    "LIVE": "UŽIVO", "LAST SESSION": "ZADNJA SESIJA",
    "Refresh now": "Osvježi", "Save weekly recap PNG to Downloads": "Spremi sedmični pregled (PNG) u Downloads",
    "Settings": "Postavke", "Back to dashboard": "Nazad na pregled", "Quit TokenWatch": "Zatvori TokenWatch",
    // compact settings
    "SETTINGS": "POSTAVKE", "APPEARANCE": "TEMA", "SHOW IN": "PRIKAŽI U", "CURRENCY": "VALUTA", "LANGUAGE": "JEZIK",
    "ALERTS": "UPOZORENJA", "LAUNCH AT LOGIN": "POKRENI PRI PRIJAVI",
    "system": "sistem", "light": "svijetla", "dark": "tamna", "notch": "notch", "menu bar": "traka menija", "on": "da", "off": "ne",
    "fetching rates…": "preuzimam kurs…",
    "Not in the menu bar? Allow TokenWatch in System Settings › Menu Bar ↗": "Nema ga u traci? Dozvoli TokenWatch u System Settings › Menu Bar ↗",
    // settings window
    "Claude limits and spend, living in your notch": "Claude limiti i potrošnja, u tvom notchu",
    "LOOK": "PRIKAZ", "Appearance": "Tema", "Follows macOS unless you pick one": "Prati macOS dok ne izabereš drugo",
    "System": "Sistem", "Light": "Svijetla", "Dark": "Tamna",
    "Language": "Jezik", "English": "English", "Bosanski": "Bosanski",
    "Show in": "Prikaži u", "Notch": "Notch", "Menu bar": "Traka menija",
    "Menu bar icon, panel opens on click": "Ikona u traci menija, panel na klik",
    "Island around the notch, opens on hover": "Island oko notcha, otvara se na hover",
    "Not showing? Allow TokenWatch in System Settings › Menu Bar": "Ne vidi se? Dozvoli TokenWatch u System Settings › Menu Bar",
    "SPEND & SHARING": "POTROŠNJA I DIJELJENJE", "Currency": "Valuta", "List API prices, no exchange rates fetched": "API cjenovnik, kurs se ne preuzima",
    "Fetching today's rates…": "Preuzimam današnji kurs…",
    "SYSTEM": "SISTEM", "Limit alerts": "Upozorenja o limitu", "Notify at 80% and 95%": "Obavijest na 80% i 95%",
    "Blocked by macOS, allow in System Settings ↗": "macOS blokira, dozvoli u System Settings ↗",
    "Launch at login": "Pokreni pri prijavi", "Start quietly, no window": "Tiho, bez prozora",
    "Allow TokenWatch in System Settings › Login Items": "Dozvoli TokenWatch u System Settings › Login Items",
    "No accounts, no telemetry. Your data stays on this Mac.": "Bez naloga, bez telemetrije. Podaci ostaju na ovom Macu.",
    "Quit": "Izađi",
    // currency picker
    "BASE": "OSNOVNE", "BALKAN": "BALKAN", "EUROPE": "EVROPA",
    "Dollar": "Dolar", "Mark": "Marka", "Forint": "Forinta", "Leu": "Lej", "Koruna": "Kruna", "Złoty": "Zlot",
    "Franc": "Franak", "Pound": "Funta", "Krona": "Kruna", "Krone": "Kruna",
    "ECB reference rates · BAM pegged to EUR · RSD, MKD, ALL: open.er-api.com": "ECB referentni kurs · BAM vezan za EUR · RSD, MKD, ALL: open.er-api.com",
    // recap
    "WEEKLY RECAP": "SEDMIČNI PREGLED", "API VALUE · 7 DAYS": "API IZNOS · 7 DANA",
    "%@%.0f%% vs last week": "%@%.0f%% od prošle sedmice", "TOP PROJECTS": "TOP PROJEKTI", "THE WEEK": "SEDMICA",
    "STREAK": "NIZ", "ACTIVE DAYS": "AKTIVNI DANI", "TOKENS": "TOKENI", "TOP MODEL": "TOP MODEL",
    "%d day": "%d dan", "%d days": "%d dana",
    // notifications
    "Session limit": "Limit sesije", "Weekly limit": "Sedmični limit", "%@ at %d%%": "%@ na %d%%",
    "Resets %@": "Reset %@", "Resets in %@": "Reset za %@", "At this pace the limit is hit %@": "Ovim tempom limit je pun %@",
    // siri
    "Session %d%%, resets in %@": "Sesija %d%%, reset za %@", "weekly %d%%, resets %@": "sedmično %d%%, reset %@",
    "at this pace the limit is hit %@": "ovim tempom limit je pun %@", "no data": "nema podataka",
    // peeks + hooks + privacy
    "Claude needs you · %@": "Claude te treba · %@", "Done · %@ · %@ · %@": "Gotovo · %@ · %@ · %@",
    "%@ reset · fresh %d%%": "%@ resetovan · %d%%", "NEEDS YOU": "TREBA TE",
    "Ping when Claude needs you": "Javi kad Claude treba tebe",
    "Adds a Notification hook to Claude Code": "Dodaje Notification hook u Claude Code",
    "Hook installed in %d profile(s)": "Hook instaliran u %d profil(a)",
    "Hide from screen sharing": "Sakrij pri dijeljenju ekrana",
    "You see it, Teams, Zoom and recordings don't": "Ti ga vidiš, Teams, Zoom i snimci ne",
]

func dur(_ d: Date) -> String {
    let m = max(0, Int(d.timeIntervalSinceNow / 60))
    if m >= 1440 { return "\(m / 1440)d \(m % 1440 / 60)h" }
    return m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m"
}

func ago(_ d: Date) -> String {
    let m = Int(-d.timeIntervalSinceNow / 60)
    if m < 1 { return L("just now") }
    if m < 60 { return L("%d min ago", m) }
    if m < 1440 { return L("%d h ago", m / 60) }
    return L("%d d ago", m / 1440)
}

func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = uiLocale
    f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "EEE HH:mm"
    return f.string(from: d)
}
