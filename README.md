<p align="center"><img src="Resources/AppIcon.png" width="160" alt="Icona di NotchTerm"></p>

# NotchTerm

Terminale a tendina (stile Quake) per macOS che esce dal notch. Premi la scorciatoia e il notch
si allarga in un terminale vero; premila di nuovo e rientra.

## Installare

Con [Homebrew](https://brew.sh):

```bash
brew install --cask massan71/notchterm/notchterm
```

Oppure scarica `NotchTerm-x.y.z.zip` dalle [Release](https://github.com/massan71/NotchTerm/releases), estrai e sposta
`NotchTerm.app` in Applicazioni. L'app non è notarizzata: la prima volta macOS la blocca. Apri
Impostazioni di Sistema → Privacy e sicurezza → "Apri comunque", oppure da Terminale:

```bash
xattr -dr com.apple.quarantine /Applications/NotchTerm.app
```

## Compilare e avviare

Bastano i Command Line Tools (non serve Xcode):

```bash
make run        # compila e avvia build/NotchTerm.app
make install    # copia in /Applications e avvia
```

`build.sh` produce un'app universale (Apple Silicon + Intel); `ARCH=arm64 ./build.sh` compila solo una architettura.
`swift test` esegue i test (config, scorciatoie, forma del notch, schede e gli script di integrazione
con zsh, bash e fish avviati davvero); la CI li esegue a ogni push.

L'app vive nella barra dei menu (icona terminale) e non ha icona nel Dock.
Scorciatoia predefinita: **⌃`** (Control + backtick).

## Il notch

A terminale chiuso il notch reagisce:

- **mouse sopra** per un attimo (0,3 s) → il terminale scende;
- **clic** → il terminale scende;
- **trascini dei file** sopra → il terminale si apre per riceverli. Rilasciali sul testo per incollare i
  percorsi (già con gli spazi protetti), oppure sulla riga delle schede per aprire una nuova scheda in quella
  cartella.

Funziona anche trascinando direttamente sul terminale aperto. Si regola in Impostazioni → Generale → Notch
o con `notchZone` nel config. Sugli schermi senza notch la zona è al centro della barra dei menu.

**⌘clic** su un link o un percorso nel terminale lo apre (browser, Finder o l'app predefinita); con
l'integrazione con la shell i percorsi relativi partono dalla cartella della shell.

## Dimensioni

Trascina il **bordo inferiore** del pannello per cambiarne l'altezza, o un **angolo in basso** per cambiare
anche la larghezza (il pannello resta centrato e si allarga da entrambi i lati). La misura viene salvata in
`config.json` (`width` e `height`, come frazione dello schermo). **Doppio clic** sul bordo o su un angolo
torna alla misura predefinita. Si regola anche da Impostazioni → Aspetto → Forma e dimensioni.

## Finestra staccata

Il pulsante nell'header (a sinistra di ✦), o la voce **Stacca in una finestra macOS** nel menu della barra,
sposta il terminale in una **finestra macOS standard**: barra del titolo con i semafori (chiudi, riduci,
ingrandisci), angoli e ombra di sistema, ridimensionamento dai bordi e schermo intero. Le schede stanno nella
barra del titolo, dopo i semafori; la finestra si sposta trascinando la barra e il doppio clic la ingrandisce.
Il pulsante rosso (o la scorciatoia) la nasconde senza chiudere le schede; cliccando su un'altra app resta
aperta, e se è coperta la scorciatoia la porta davanti. Posizione e misura le ricorda macOS. Il pulsante 📌
riaggancia il terminale in alto (`"detached": true/false` in `config.json`).

## Impostazioni

Menu nella barra → **Impostazioni…** (o ⌘, dentro il terminale). Sezioni: Generale (scorciatoia
con registrazione dal vivo, schermo, comportamento, avvio al login), Aspetto (temi, materiale, font, forma),
Animazione (con pulsante di prova), Musica, Shell e AI. Le modifiche si applicano subito e vengono salvate in `config.json`,
scrivendo solo le voci cambiate.

## Liquid Glass

I temi `glass` e `glass-clear` usano il materiale Liquid Glass di macOS 26+ (`NSGlassEffectView`): il desktop
si vede attraverso il pannello, sfocato, con un bordo luminoso. Sulle versioni precedenti si ripiega su una
sfocatura classica. Il materiale si può usare anche con gli altri temi: `"material": "glass"`.

## Comandi in corso e avviso a fine comando

Lanci una build lunga e chiudi il terminale: dopo qualche secondo il notch si allarga appena ai lati e mostra
il tempo trascorso e un anello che gira (con più comandi in corso, anche quanti sono). Un clic lo riapre sulla
scheda del comando. Quando finisce, il notch si allarga con il comando, l'esito (✓ o ✗ con il codice d'uscita)
e la durata; un clic sull'avviso riapre il terminale su quella scheda. Se il terminale è aperto su un'altra
scheda, quella scheda mostra ✓ o ✗ nel titolo.

Quando si sa a che punto è il comando, al posto dell'anello compaiono la **percentuale** e una **barra di
progresso**. L'avanzamento si ricava, in quest'ordine:

1. da quello che il programma dichiara con la sequenza standard OSC 9;4 (rosso in caso di errore, giallo in pausa);
2. da ciò che stampa: `45%`, `[72 / 73]`, `Step 3/10`. Un numero che non cambia (`Copertura: 87%`) viene ignorato;
3. da quanto è durato lo stesso comando nella stessa cartella le volte precedenti. È una stima: si riconosce dal
   `~`, dal colore più tenue e non supera il 95%.

Le durate stanno in `~/Library/Application Support/NotchTerm/durations.json`; dei comandi si conserva solo
un'impronta, non il testo. La barra si spegne con `"progressBar": false` in `commandNotify`.

Per default l'indicatore compare dopo 3 secondi e l'avviso per i comandi che durano almeno 10 secondi; si
regola in Impostazioni → Shell o con `commandNotify` nel config. Editor, pager, `ssh`, `tmux` e simili sono
esclusi: l'elenco è `commandNotify.ignore`.

Funziona con **zsh**, **bash** (anche il bash 3.2 di macOS) e **fish** grazie a una piccola integrazione che
NotchTerm attiva da solo, senza toccare i tuoi file. Gli script stanno in
`~/Library/Application Support/NotchTerm/shell-integration`:

- **zsh** parte con `ZDOTDIR` puntato alla cartella di NotchTerm, il cui `.zshenv` ripristina subito il tuo
  `ZDOTDIR`, carica i tuoi file di avvio come sempre e aggiunge gli hook.
- **bash** parte con `--rcfile` su uno script che carica prima i tuoi file (`.bash_profile`/`.profile` per le
  shell di login, altrimenti `.bashrc`) e poi aggiunge gli hook a `PROMPT_COMMAND` e alla trap `DEBUG` (se
  usi già una trap `DEBUG`, per esempio bash-preexec, resta la tua e l'inizio del comando non viene segnalato).
- **fish** trova lo script in `XDG_DATA_DIRS` (`fish/vendor_conf.d`); lo script poi ripristina la variabile.

Si disattiva con `"shellIntegration": false`.

Con altre shell basta emettere a fine comando la sequenza
`ESC ] 7501 ; id=notchterm : state=done|error : title=<comando in base64> : msg=<"codice durata" in base64> BEL`
(e `state=working` all'inizio).

## Claude Code nel notch

Avvii `claude` in una scheda, chiudi il terminale e il notch racconta a che punto è:

- **sta lavorando:** indicatore viola con il tempo trascorso;
- **aspetta te:** il notch si allarga con la richiesta (un permesso, una domanda) e poi resta una mano ambra finché non rispondi;
- **ha finito:** avviso con la prima riga della risposta.

Un clic porta alla scheda giusta; a terminale aperto le altre schede mostrano ✋ o ✓. I permessi si danno sempre nel
terminale, dove si vede cosa si autorizza. Funziona con più sessioni insieme e dentro tmux, nelle schede aperte da
questa versione in poi.

NotchTerm aggiunge i suoi hook solo all'esecuzione (`claude --settings …`, dalla funzione `claude` dell'integrazione
con la shell): le tue impostazioni di Claude Code non vengono modificate. Gli eventi passano da file privati in
`~/Library/Application Support/NotchTerm/claude`, cancellati appena letti. Si disattiva con `"claudeInNotch": false`.

## Palette dei comandi

**⌘P** cerca in un posto solo comandi salvati, schede, server SSH, sessioni tmux, azioni dell'app, temi e cronologia
della shell. Un comando scelto viene scritto nel prompt **senza eseguirlo**.

**⌘S** su una voce della cronologia la salva tra i comandi, **⌘⌫** la toglie. I comandi salvati possono avere campi da
riempire, scritti tra doppie graffe:

```json
"snippets": [
  { "name": "copia sul server", "command": "rsync -av {{file}} {{server}}:/srv/" }
]
```

## Server SSH

I server di `~/.ssh/config` (compresi gli `Include`) sono nella palette e nel menu nella barra → **Server SSH**: si apre
una scheda già collegata. Finché una scheda è su un server, linguetta e bordo in alto prendono il suo colore: **rosso** se
nel nome c'è `prod`, altrimenti uno fisso per ogni server. Si scelgono con
`"sshColors": { "*.esempio.it": "#51CF66" }`; `"sshTint": false` li toglie.

## Anteprima dei file

**⌥clic** su un percorso nel terminale (anche `file.swift:12:5`) ne apre l'anteprima: immagini, PDF, testi, video. Nel
selettore ⌘O basta **spazio** con il campo vuoto, o **⌘Y**. Esc o spazio la chiudono.

## Avvisi sul telefono

Quando non sei al Mac (schermo bloccato, o fermo da qualche minuto) la fine dei comandi oltre i 30 secondi e gli avvisi di
Claude Code possono arrivare sul telefono, tramite [ntfy](https://ntfy.sh). È spento finché non lo attivi:

1. installa l'app gratuita **ntfy** sul telefono;
2. in Impostazioni → Collegamenti attiva gli avvisi e copia l'argomento;
3. iscriviti a quell'argomento dall'app e premi **Manda una prova**.

Gli avvisi passano da ntfy.sh (o da un tuo server) e **chi conosce l'argomento può leggerli**: il nome è casuale, non
condividerlo. Il testo dei comandi e delle risposte parte solo con l'opzione apposita.

## Blocchi dei comandi

Ogni comando è raggruppato con il suo output da una **barretta a sinistra**: verde se è riuscito, rossa se è
fallito, grigia mentre gira. Passandoci sopra si leggono comando, esito e durata; un clic apre il menu del
blocco: copia l'output, copia il comando, riscrivilo nel prompt, spiegalo con l'AI.

| Scorciatoia | Azione |
|---|---|
| ⌘↑ / ⌘↓ | Comando precedente / successivo |
| ⌘⇧C | Copia l'output del blocco scelto (o dell'ultimo comando) |
| ⌘⇧E | Spiega il blocco scelto con l'AI |

Esc, o qualunque tasto scritto, torna al prompt. I blocchi usano i segni standard OSC 133 emessi
dall'integrazione con zsh, bash e fish; si nascondono con `"commandBlocks": false`.

## Selettore di file

**⌘O** apre l'elenco della cartella corrente: scrivi per cercare anche nelle sottocartelle, ↑ ↓ per muoverti,
→ entra in una cartella, ← torna su, Invio inserisce il percorso nel prompt, già pronto per la shell.

## tmux

Con **Impostazioni → Shell → Apri le nuove schede in tmux** (o `"tmux": {"enabled": true}`) ogni nuova scheda è
una sessione tmux: chiudendo o aggiornando NotchTerm le shell e i comandi in corso **continuano**, e alla
riapertura le schede si ricollegano. Serve tmux 3.3 o successivo (`brew install tmux`).

- **⌘W** o `exit` chiudono la sessione; **⌃B D** la lascia attiva in background.
- Menu nella barra → **Sessioni tmux** apre in una scheda le sessioni senza scheda e quelle che hai già nel tuo tmux.
- Avviso a fine comando, indicatore nel notch, cartella corrente e ⌘↑ / ⌘↓ funzionano anche dentro tmux, in ogni
  riquadro. Le barrette dei blocchi e ⌘⇧C no: lì la cronologia la tiene tmux.
- NotchTerm usa un suo server (`tmux -L notchterm`), quindi le tue sessioni non vengono toccate. Il tuo
  `~/.tmux.conf` viene letto comunque; `"statusLine": true` mostra la barra di stato di tmux.

Nelle sessioni aperte da te (`tmux` scritto a mano) l'integrazione con la shell non è attiva.

## Parametri vitali

In fondo al terminale una barra sottile mostra **CPU**, **memoria** in uso e **temperatura** della CPU, con
l'icona e il valore che diventa arancione o rosso quando sale troppo. Si possono aggiungere **batteria**,
**rete** (↓ ↑ al secondo), **disco libero** e **carico medio**, togliere le voci che non servono o nascondere
la barra: Impostazioni → Generale → Parametri vitali, o in `config.json`:

```json
"statusBar": { "enabled": true, "items": ["cpu", "ram", "temp", "battery"], "interval": 2 }
```

L'ordine di `items` è quello in cui compaiono; passando il mouse sulla barra si vedono i dettagli. I valori
si leggono solo mentre il terminale è aperto. La temperatura è la media dei sensori dei core su Apple Silicon;
dove non è leggibile compare lo stato termico di macOS, quando non è normale.

## Assistente AI

Quattro aiuti dentro il terminale, che partono solo quando li chiedi:

- **✦ o ⌘J — chat.** Il pulsante ✦ nell'header (accanto al **+**) apre l'assistente in una **finestra a sé,
  agganciata a destra del terminale**, alta quanto il terminale e che lo segue quando lo sposti o lo
  ridimensioni. Chiedi quello che vuoi su comandi, errori e strumenti, e continua il discorso. Spunta
  **Allega l'output** per includere nel messaggio le ultime righe del terminale. I comandi suggeriti compaiono
  in verde e **Inserisci il comando** li scrive nel prompt; **Nuova chat** ricomincia. La conversazione resta
  finché non la azzeri o chiudi NotchTerm. Se a destra non c'è spazio, la finestra resta dentro lo schermo.
- **⌘I — dal linguaggio naturale al comando.** Nella stessa finestra a destra scrivi cosa vuoi fare
  («trova i file più grandi di 100 MB», «comprimi questa cartella in un zip») e ricevi il comando con una
  riga di spiegazione. Invio (o **Inserisci**) lo scrive nel prompt **senza eseguirlo**: lo controlli e premi
  Invio tu. I comandi che cancellano o sovrascrivono sono segnalati con ⚠️.
- **Spiega l'errore.** Quando un comando fallisce, l'avviso dal notch ha il pulsante **Chiedi a Claude** (o
  **Chiedi all'AI**); nel terminale basta **⌘⇧E** dopo l'errore. La risposta spiega la causa e, se c'è, propone
  il comando che la risolve, da inserire con un clic.
- **⌘⇧E sul testo selezionato** — un log, un errore del compilatore, un comando trovato in rete — lo spiega.

Esc (o ⌘W nella finestra dell'assistente) la chiude; si chiude anche insieme al terminale.

### Fornitori

Si sceglie in Impostazioni → AI:

| Fornitore | Note |
|---|---|
| **Claude** (predefinito) | API nativa di Anthropic, modello predefinito `claude-opus-5-5`. Chiave da [console.anthropic.com](https://console.anthropic.com/settings/keys) |
| OpenAI, Google Gemini, OpenRouter | Tramite il formato compatibile OpenAI; il modello va indicato (c'è **Carica elenco**) |
| **Ollama Cloud** | I modelli di Ollama in cloud su `ollama.com`, con la chiave del tuo account; modello predefinito `gemma4:31b`, gli altri con **Carica elenco** |
| **Ollama**, **LM Studio** | Modelli locali: niente chiave, niente costi e l'output del terminale non esce dal Mac |
| Personalizzato | Qualsiasi servizio compatibile OpenAI: indirizzo, modello ed eventuale chiave |

Le chiavi stanno nel **Portachiavi di macOS** (una per fornitore), non in `config.json`. Dopo un aggiornamento
dell'app macOS può chiedere di nuovo il permesso di leggerle: scegli «Consenti sempre». **Prova** verifica
chiave, indirizzo e modello con una richiesta minima.

**Cosa viene inviato:** nella chat i tuoi messaggi (con le righe del terminale solo se spunti «Allega»), la
shell e la cartella corrente; con ⌘I la richiesta, il nome della shell e la cartella corrente; per spiegare un
errore anche il comando, il codice d'uscita e le ultime righe del terminale (60 per default, `ai.contextLines`);
con ⌘⇧E il testo selezionato. Nient'altro, e mai senza che tu lo chieda.

## Spotify e Apple Music

NotchTerm segue il brano in riproduzione su Spotify o Apple Music:

- **Mini-player** a destra del notch quando il terminale è aperto: copertina, titolo, artista e ⏮ ⏯ ⏭.
  Clic sul titolo per aprire il lettore.
- **Avviso al cambio brano**: a terminale chiuso il notch si allarga per qualche secondo con copertina e
  comandi, come la Dynamic Island. Con il mouse sopra resta aperto.

Il brano lo si legge dalle notifiche che i lettori già pubblicano, senza permessi. Per comandare la
riproduzione macOS chiede una volta il permesso di **Automazione**. NotchTerm non avvia mai il lettore.
Le copertine di Spotify arrivano dal servizio oEmbed pubblico di Spotify.
Tutto si regola in Impostazioni → Musica.

## Personalizzazione

Il file di configurazione è `~/.config/notchterm/config.json` (si apre dal menu, o con ⌘, dentro il terminale).
Si ricarica **da solo al salvataggio**. Basta scrivere le chiavi da cambiare, per le altre valgono i default.

| Chiave | Default | Descrizione |
|---|---|---|
| `hotkey` | `"ctrl+`"` | Es. `"option+space"`, `"cmd+shift+t"`, `"f12"` |
| `width`, `height` | `0.55`, `0.45` | ≤ 1 = frazione dello schermo, altrimenti pixel |
| `theme` | `"notch"` | `notch`, `glass`, `glass-clear`, `dracula`, `nord`, `gruvbox`, `tokyo-night`, `catppuccin`, `solarized-dark`, `paper` |
| `colors` | `{}` | Override: `background`, `foreground`, `cursor`, `selection`, `ansi` (16 colori `#RRGGBB`) |
| `material` | dal tema | `solid`, `blur`, `glass` (Liquid Glass), `glass-clear` |
| `opacity` | dal tema | Opacità della tinta di sfondo (0–1) |
| `borderOpacity` | dal tema | Intensità del bordo luminoso (0 = nessuno) |
| `font` | `{"name": "", "size": 13}` | Nome vuoto = SF Mono |
| `cursorStyle` | `"block-blink"` | `block`, `bar`, `underline`, con `-blink` opzionale |
| `cornerRadius` | `22` | Raggio degli angoli in basso |
| `earRadius` | `10` | Raccordi concavi in alto, come il notch hardware |
| `padding` | `14` | Margine attorno al testo |
| `animation` | `{"style": "spring", "duration": 0.42, "damping": 0.82}` | `spring`, `ease`, `none`; `damping` più basso = più rimbalzo |
| `hideOnFocusLoss` | `true` | Si chiude quando clicchi altrove |
| `detached` | `false` | Terminale in una finestra macOS standard invece che agganciato in alto (vedi sopra) |
| `position` | `"notch"` | `"notch"`: tutto esce dal notch, sopra la barra dei menu; `"menubar"`: pannello, avvisi e indicatore dei comandi compaiono sotto la barra dei menu, che resta visibile |
| `screen` | `"notch"` | Schermo: `"notch"` (quello col notch), `"main"`, `"mouse"` o uno preciso, `"display:<nome>"` (anche dal menu nella barra → Schermo) |
| `shell`, `shellArgs` | `$SHELL`, `["-l"]` | Shell da avviare |
| `workingDirectory` | `"~"` | Cartella iniziale |
| `env` | `{}` | Variabili d'ambiente aggiuntive |
| `restartShellOnExit` | `true` | Riavvia la shell dopo `exit` |
| `showHeader` | `true` | Titolo/cartella a sinistra del notch |
| `optionAsMeta` | `true` | Option come Meta (readline/emacs) |
| `newTabInheritsDirectory` | `true` | Le nuove schede si aprono nella cartella della scheda corrente |
| `maxTabWidth` | `170` | Larghezza massima di una linguetta |
| `media` | `{"enabled": true, "showInHeader": true, "peekOnTrackChange": true, "peekDuration": 4}` | Spotify / Apple Music |
| `notchZone` | `{"hoverToOpen": true, "hoverDelay": 0.3, "clickToOpen": true, "dropFiles": true}` | Il notch a terminale chiuso |
| `commandNotify` | `{"enabled": true, "minDuration": 10, "notifyOnSuccess": true, "liveIndicator": true, "liveIndicatorDelay": 3, "progressBar": true, "ignore": ["vim", "less", "ssh", …]}` | Indicatore dei comandi in corso e avviso a fine comando |
| `ai` | `{"enabled": true, "provider": "claude", "model": "", "baseURL": "", "contextLines": 60}` | Assistente AI (`model`/`baseURL` vuoti = predefiniti del fornitore) |
| `autoTheme` | `{"enabled": false, "light": "paper", "dark": "notch"}` | Tema che segue l'aspetto chiaro o scuro di macOS |
| `claudeInNotch` | `true` | Mostra nel notch cosa fa Claude Code |
| `snippets` | `[]` | Comandi salvati: `{"name": …, "command": …}` |
| `sshTint`, `sshColors` | `true`, `{}` | Colori delle schede collegate a un server |
| `push` | `{"enabled": false, "server": "https://ntfy.sh", "topic": "", "awayMinutes": 3, "details": false}` | Avvisi sul telefono |
| `commandBlocks` | `true` | Barrette che raggruppano ogni comando con il suo output |
| `scrollback` | `5000` | Righe di cronologia per scheda (vale per le nuove schede) |
| `tmux` | `{"enabled": false, "path": "", "statusLine": false}` | Nuove schede dentro tmux (`path` vuoto = lo cerca da solo) |
| `statusBar` | `{"enabled": true, "items": ["cpu", "ram", "temp"], "interval": 2}` | Barra dei parametri vitali (voci: cpu, ram, temp, battery, net, disk, load) |
| `shellIntegration` | `true` | Integrazione zsh, bash e fish (serve a indicatore, avviso e cartella corrente) |
| `restoreTabs` | `true` | All'avvio riapre le schede nelle loro cartelle |
| `fallbackNotchWidth` | `190` | Larghezza del notch simulato sugli schermi senza notch |

Esempio:

```json
{
  "hotkey": "option+space",
  "theme": "tokyo-night",
  "width": 1000,
  "height": 0.5,
  "material": "glass",
  "opacity": 0.3,
  "font": { "name": "JetBrains Mono", "size": 14 },
  "animation": { "style": "spring", "damping": 0.65 }
}
```

## Schede

Le linguette stanno a sinistra del notch, il pulsante **+** a destra. Con una sola scheda si vede solo il titolo.
Clic per selezionare, × o clic centrale per chiudere.

| Scorciatoia | Azione |
|---|---|
| ⌘T | Nuova scheda (nella cartella corrente) |
| ⌘W | Chiudi scheda (sull'ultima: nasconde il pannello e riavvia la shell) |
| ⌘1 … ⌘8, ⌘9 | Vai alla scheda n / all'ultima |
| ⌃Tab, ⌃⇧Tab | Scheda successiva / precedente |
| ⌘⇧] ⌘⇧[ (o ⌘⇧→ ⌘⇧←) | Scheda successiva / precedente |
| ⌘⌥← / ⌘⌥→ | Sposta la scheda |

Quando la shell di una scheda termina (`exit`) la scheda si chiude; se era l'ultima, la shell riparte.

All'avvio NotchTerm riapre le schede della volta precedente, ognuna nella sua cartella (salvate in
`~/Library/Application Support/NotchTerm/tabs.json`; le cartelle sparite si saltano). Si disattiva con
`"restoreTabs": false` o da Impostazioni → Generale.

## Altre scorciatoie dentro il terminale

⌘F cerca nello storico (⌘G / ⌘⇧G successivo / precedente, Esc chiude) · ⌘P palette dei comandi · ⌘O scegli un file · ⌥clic anteprima · ⌘↑ ⌘↓ comando precedente / successivo · ⌘⇧C copia l'output · ⌘I chiedi un comando all'AI ·
⌘⇧E spiega selezione o ultimo errore · ⌘J chat con l'AI · ⌘C copia · ⌘V incolla · ⌘A seleziona tutto · ⌘K pulisci · ⌘+ / ⌘− / ⌘0 dimensione testo · ⌘, impostazioni

## Aprire da script

```bash
osascript -l JavaScript -e 'ObjC.import("Foundation"); $.NSDistributedNotificationCenter.defaultCenter.postNotificationNameObjectUserInfoDeliverImmediately("net.sangalli.notchterm.toggle", $(), $(), true)'
```

Sostituisci `toggle` con `newtab` per una nuova scheda, `settings` per le impostazioni o `peek` per mostrare l'avviso del brano. Utile per Raycast, Comandi Rapidi o skhd.

## Struttura

- `Sources/NotchTerm/NotchShape.swift` — forma del notch e misure del notch hardware
- `Sources/NotchTerm/NotchController.swift` — pannello, animazione, gestione schede e scorciatoie
- `Sources/NotchTerm/TerminalSession.swift` — una scheda: terminale SwiftTerm + shell
- `Sources/NotchTerm/TabBar.swift` — linguette nell'header
- `Sources/NotchTerm/Config.swift` — configurazione JSON e ricarica automatica
- `Sources/NotchTerm/Themes.swift` — temi inclusi e materiale di sfondo
- `Sources/NotchTerm/ShellIntegration.swift` — hook zsh, bash e fish: inizio/fine comando e cartella corrente
- `Sources/NotchTerm/ActivityIndicator.swift` — indicatore nel notch dei comandi in corso
- `Sources/NotchTerm/SystemStats.swift`, `StatusBar.swift` — parametri vitali e barra in fondo al terminale
- `Sources/NotchTerm/CommandBlocks.swift` — blocchi dei comandi: lettura dal terminale e barrette
- `Sources/NotchTerm/Tmux.swift` — server, sessioni e comandi tmux
- `Sources/NotchTerm/FilePicker.swift` — selettore di file (⌘O)
- `Sources/NotchTerm/CommandProgress.swift` — avanzamento dei comandi: dichiarato, letto dall'output o stimato
- `Sources/NotchTerm/Agent.swift` — Claude Code: hook, eventi e stato
- `Sources/NotchTerm/Palette.swift` — palette, comandi salvati e cronologia
- `Sources/NotchTerm/SSH.swift`, `Preview.swift`, `Push.swift` — server SSH, anteprima dei file, avvisi sul telefono
- `Sources/NotchTerm/TabStore.swift` — schede salvate e ripristinate all'avvio
- `Sources/NotchTerm/AI.swift` — fornitori, Portachiavi, client in streaming (Claude e compatibili OpenAI), prompt
- `Sources/NotchTerm/AIOverlay.swift` — contenuto della finestra dell'assistente (chat, comandi, spiegazioni)
- `Sources/NotchTerm/NotchZone.swift` — il notch a terminale chiuso: mouse, clic, file trascinati
- `Sources/NotchTerm/NowPlaying.swift` — Spotify / Apple Music: stato, comandi, copertine
- `Sources/NotchTerm/MediaViews.swift` — mini-player e avvisi dal notch (brano, fine comando)
- `Sources/NotchTerm/Settings.swift` — finestra Impostazioni (SwiftUI)
- `Sources/NotchTerm/HotKey.swift` — scorciatoia globale (Carbon, nessun permesso richiesto)
- `Sources/NotchTerm/main.swift` — app e menu nella barra
- `Tests/NotchTermTests` — test (`swift test`)
- `scripts/make-icon.swift`, `scripts/make-icon.sh` — disegnano l'icona e generano `Resources/AppIcon.icns`

## Release

La CI (GitHub Actions, `.github/workflows/build.yml`) compila l'app universale a ogni push e allega lo zip
come artefatto. Per pubblicare una versione:

1. aggiorna `CFBundleShortVersionString` e `CFBundleVersion` in `Resources/Info.plist`;
2. fai commit e crea il tag corrispondente, es. `git tag -a v0.4.0 -m "NotchTerm 0.4.0"`;
3. `git push origin main v0.4.0`.

La CI controlla che il tag corrisponda alla versione, crea la release con zip e checksum e, se è impostato il
secret `TAP_TOKEN`, aggiorna il cask in [homebrew-notchterm](https://github.com/massan71/homebrew-notchterm).
In alternativa il cask si aggiorna a mano con `scripts/update-cask.sh <versione> <sha256>`.

## Requisiti

- macOS 13 o successivo (Liquid Glass richiede macOS 26+)
- Command Line Tools o Xcode con Swift 5.9+

## Licenza

[MIT](LICENSE) © 2026 Max Sangalli. Usa [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT) per l'emulazione del terminale.
