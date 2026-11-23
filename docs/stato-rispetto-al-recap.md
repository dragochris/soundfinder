# Stato del codice rispetto al recap del 18/10/2026

Confronto fatto il 22/10/2026 leggendo codice e README e provando l'app su una libreria di prova (160 file).
Riferimento: `docs/recap-2026-10-18.md`. **Fatto** = c'è e funziona come chiesto; **parziale** = c'è qualcosa ma
non come chiesto; **da fare** = non c'è. Le note dicono cosa c'è oggi.

## Principi

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Nessuna automazione obbligatoria, per app e per libreria | Fatto | Impostazioni ▸ Automation: analisi, proposte di tipo/tag/categoria UCS, cartelle osservate; interruttore per l'app e scelta propria per ogni cartella. Le proposte restano in sospeso fino alla conferma. |
| 2 | Offline per impostazione | Fatto | L'app non fa nessuna connessione di rete. Nessun collegamento online esiste ancora. |
| 3 | File su disco o NAS, database sempre locale | Fatto | Il catalogo sta in `~/Library/Application Support/SoundFinder`; un catalogo nuovo si può però salvare dove si vuole (File ▸ New Catalogue), anche su una cartella di rete: da impedire o avvisare (vedi incoerenze). |
| 4 | Tutto elaborato in anticipo, uso scattante | Parziale | Analisi, loudness e anteprime della forma d'onda in background. Da misurare e migliorare in Fase 1 (refresh dopo Done, filtri su 96 000 suoni). |
| 5 | Prima la base, italiano per ultimo | — | Regola di lavoro. Le stringhe vecchie hanno già l'italiano, quelle nuove no. |

## Definizioni

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Tipo: uno per file, ereditato da cartella/libreria, "non classificato" normale, quattro valori | Parziale (semantica confermata il 26/10, vedi risposte) | Un tipo per file, vuoto = non classificato. Ma i valori sono tre (Cinema, Effects, Musical) e non c'è ereditarietà: all'import si può dare un tipo a ogni sottocartella, che viene scritto sui suoni una volta sola; i file aggiunti dopo non lo ereditano. |
| 2 | AI: solo Music sì/no con certezza; altri tipi da nome e cartella, in sospeso | Parziale | Proposte con certezza solo da nomi di file e cartelle (parole come loop, bpm, tonalità, ambience…), per tutti e tre i tipi. Nessuna analisi audio che decida Music. |
| 3 | Categoria: dal prefisso prima del primo "_" oppure manuale, più di una, schema UCS | Parziale | Categorie manuali multiple: sì. Automatica: solo se il nome inizia con un CatID UCS (serve importare la lista UCS), come proposta. Il prefisso tipo `ESM_`, `FF_` non è riconosciuto. |
| 4 | Tag liberi e gerarchici; Lista = playlist + smart collection con interruttore | Parziale | Tag gerarchici con "/": fatto. Playlist e smart collection sono due sezioni separate. |
| 5 | Qualità, lossless, duplicati, BPM, tonalità solo per Music | Da fare | Nessuna di queste funzioni esiste. |

## Fase 0

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Tabella | Fatto | Questo documento. |
| 2a | Crash navigando nell'elenco (`ldp x29, x30`) | Non si riproduce | Era l'errore "No Observable object of type LibraryViewModel", corretto a ottobre: le viste trovano libreria e player con chiavi d'ambiente che hanno sempre un valore. Prova del 22/10: ~50 spostamenti rapidi con ↑↓, Pagina giù, Fine, Inizio e selezione multipla, con Auto Play attivo: nessun crash. Non provato in Dock Mode (la striscia sarebbe comparsa sopra l'app a schermo intero che stavi usando). |
| 2b | Barra di scorrimento ferma durante la lettura | Non si riproduce | Prova del 22/10: la testina avanza (0,47 → 0,94 → 1,33 s). È disegnata da una superficie AppKit con display link. |
| 3 | README obsoleto (Favorites, Triage, "Musical") | Fatto in parte | Il README descrive il codice com'è oggi, e Favorites, Triage e "Musical" ci sono ancora. Ho aggiunto in testa una sezione "Cambiamenti decisi" che rimanda al recap; le descrizioni cambiano quando cambia il codice (Fasi 2 e 5). |
| 4 | Incoerenze | Fatto | Elenco sotto. |
| 5 | Colonna Layout → solo Channels, dettaglio nel tooltip | Fatto | Colonna Layout tolta. Channels mostra Mono, Stereo, 5.1…; il tooltip (e quello nel player) dice per esempio "7.1.4 · 12 channels". |

Trovato e corretto durante la prova: l'elenco delle librerie spente era salvato una sola volta per tutta l'app, con
chiavi "numero|nome" che hanno senso solo dentro un catalogo; aprendo un altro catalogo compariva "Clear filters" senza
filtri attivi, e una libreria con lo stesso numero e nome sarebbe stata nascosta. Ora ogni catalogo ha il suo elenco (il
catalogo principale tiene il tuo).

## Fase 1: prestazioni e lista (fatta il 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Navigazione scattante, nessun blocco dopo Done | Fatto | Misurato su una copia del catalogo reale (96 319 suoni), build Debug: **Done dopo una cartella** da ~3 100 ms di thread principale occupato a **199 ms** al massimo; entrare in una cartella 150 ms, cercare 166 ms, ordinare 131 ms. Cause tolte: la `Table` di SwiftUI (2,1 s a ricostruire 96 000 righe) e la ricerca sul thread principale (0,8 s). Ora la lista è un `NSTableView`, la ricerca gira su una seconda connessione in un thread di fondo, l'ordinamento pure. |
| 2 | Nomi senza estensione, niente "bit"/"kHz", durate, Label dopo la stella | Fatto | Nomi senza estensione; Sample Format `44.1 · 24` (tooltip `44.1 kHz · 24 bit`); durate `0.4 s`, `6 s`, `12 s`, `01:06`, `1:00:06` (sotto i 10 s un decimale, come approvato); colonna Label (pallino) subito dopo play e stella. L'"icona del tipo" per ora è l'icona a onda accanto al nome: le quattro icone arrivano in Fase 2. |
| 3 | Colonne strette e centrate, larghezze fisse | Fatto | Centrate e strette: Duration, Format, Library, Channels, Sample Format (e le misure: Loudness, True Peak…). Larghezza fissa: Rating (5 stelle), Type (la parola più lunga, "Sound design"), Sample Format, Added. Il resto: Name e Description si allargano, Library/Categories/Tags e le colonne di registrazione si ridimensionano. La configurazione di base sta in una finestra normale senza scorrere di lato. |
| 4 | Grigio sotto il mouse, blu solo per la traccia in riproduzione o visualizzata | Fatto | Riga sotto il mouse: grigio chiaro; selezionata: blocco grigio; blu solo per il suono che suona o che è nel player (la riga selezionata se è una sola). Con più righe selezionate nessuna è blu. Verificato nel banco di prova senza finestra (hover, colori); non guardato dal vivo perché lo schermo era bloccato. |
| 5 | Barra superiore e barra di stato | Fatto | Barra: tolti Play, Loop, Show in Finder, Choose Folder; aggiunto **Import**; restano Auto Play, Filters, Triage, Dock Mode, Rescan, tutti con tooltip. ⌘R (Show in Finder) ora è in *File ▸ Show in Finder*. Drag tolto dal player (punto 11 delle risposte). Barra di stato: barra di avanzamento con conteggio, velocità e tempo rimasto per scansione, analisi, indicizzazione ed export; a fine lavoro "Analyzed 8 412 sounds in 3 min 12 s" per 30 secondi. |

## Fase 2: struttura (fatta il 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Sidebar comprimibile, via Favorites, voci per tipo, List unica | Fatto | Primo gruppo senza intestazione: All Sounds, Recently Added, Starred, i quattro tipi (icona e conteggio), poi Suggestions, Missing Files e Hidden Clips quando ce ne sono. Sezioni Lists, Libraries, Categories, Tags, Presets: si chiudono e restano come lasciate. Lists unisce playlist e smart collection: "New List…", "New Smart List…", menu con interruttore Smart, Edit Rules, Rename, Export, Delete. Le smart collection esistenti sono diventate liste smart. |
| 2 | Librerie: click mostra i file, sottocartelle ad albero, seleziona tutte, rinomina di visualizzazione, icone per locale/esterno/NAS | Fatto | Albero come la vista a elenco del Finder: cartelle importate (icona del volume: questo Mac, disco esterno, rete, non raggiungibile), poi librerie con casella, poi sottocartelle più piccole e in grigio (nome e conteggio). Click = mostra i file della cartella (di nuovo click = esce). "All" / "None" nell'intestazione. Menu: Type ▸, Rename… (solo nome mostrato, il disco non cambia), Icon ▸ (o Default), Show Only This Library, Show in Finder. "Rete" è solo il riconoscimento per l'icona: nient'altro del NAS (in sospeso). |
| 3 | Tipi: migrazione v13, ereditarietà, icone | Fatto | Schema v13: Cinema → Foley/Field, Effects → Sound design segnato "da rivedere" (il segno è nel database, la Revisione che lo mostra è Fase 5), Musical → Music; le regole delle smart collection convertite. Il tipo si dà alla cartella e i suoni dentro lo ereditano (vince la cartella più vicina; anche i file aggiunti dopo); un tipo dato al singolo file resta suo, "Follow the Folder" lo riporta a quello della cartella. Senza tipo = "Not classified". Nella lista l'icona accanto al nome è quella del tipo nel suo colore (verde, viola, arancio, blu; onda grigia senza tipo). L'import dà il tipo alla cartella, non a ogni suono. Test di migrazione da fixture v12. |
| 4 | Categorie automatiche dal prefisso, disattivabili | Fatto | Due regole: CatID UCS, altrimenti sigla prima del primo "_" (2–6 maiuscole o cifre, almeno una lettera: `ESM_`, `FF_`, `BBC_`). Restano proposte in Suggestions, come hai scelto. Si spengono con lo stesso interruttore di prima (ora "a UCS CatID, or a code like ESM_"), per app e per cartella. Le categorie a mano restano come prima. |

Scelte fatte con te per la Fase 2: albero che parte dalle cartelle importate; solo sigle maiuscole; categorie automatiche come proposte; liste "manuali + regole" (i suoni messi a mano restano sempre, Smart acceso aggiunge quelli delle regole, spento restano solo quelli a mano).

Non toccato in Fase 2: Triage c'è ancora (va via con la Revisione, Fase 5); il catalogo reale non è stato aperto con la nuova versione (resta a v12 finché non lanci l'app, poi migra a v13 da solo).

## Fase 3: player e master (fatta il 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Aperto solo con un file selezionato, compatto e ingrandibile, si chiude da solo; in stop il puntatore non avvia; niente click all'avvio e nel loop | Fatto | Il player si apre selezionando un solo file (o quando un suono parte), si chiude senza selezione o con più file selezionati, e da solo 30 s dopo l'ultima riproduzione o l'ultimo passaggio del mouse. Parte compatto; si ingrandisce trascinando il bordo e ricorda l'altezza. Click sulla forma d'onda: in stop sposta solo il cursore (Spazio o ▶︎ partono da lì), mentre suona continua da lì. Click: dissolvenza di 5 ms all'avvio dentro il file (non dall'inizio, per non ammorbidire gli attacchi), alla fine dentro il file e incrocio alla giunta del loop; pausa, stop e cambio di suono sfumano invece di tagliare. Verificato nei test offline, non ancora ascoltato. |
| 2 | Una sola waveform, mix waveform/spettrogramma, impostazioni spettrogramma, dB/LUFS | Fatto | Una forma d'onda: in stereo sinistro sopra e destro sotto la linea centrale (L e R), mono attorno alla linea; più di due canali restano una corsia ciascuno (scelta mia, da confermare). La striscia panoramica appare solo con lo zoom. Slider di mix: a sinistra solo waveform, a destra solo spettrogramma, al centro entrambi. Popup dello spettrogramma: scala log/lineare, colori (Heat, Ice, Gray), qualità FFT (1024–8192). Il valore del master mostra dB o LUFS: un clic cambia. |
| 3 | Via il volume del file; velocità vicino ai trasporti; controlli a sinistra e master a destra sulla stessa riga; Reverse con Mono/Match/Normalize | Fatto | Lo slider del volume non c'è più: il volume è il fader master. Una riga: inizio, play, stop, loop, velocità, poi Normalize, Match, Mono, Reverse; a destra il master. |
| 4 | Fader nel meter come Logic, limiter con indicatore, un solo slot AU | Fatto | Il fader scorre sopra i due meter (trascina, doppio clic = 0 dB). Spia del limiter che si accende quando lavora (il tooltip dice di quanti dB). Un solo slot plugin, solo Audio Unit, caricato fuori processo: scelta per produttore, finestra del plugin, Bypass, Rimuovi; plugin e impostazioni tornano al lancio successivo. Il plugin vale solo per l'ascolto: Send to ed export non lo applicano (scelta mia). |

Scelte fatte con te per la Fase 3: chiusura dopo 30 s; stereo con sinistro sopra e destro sotto; via lo slider del volume; il plugin si ricorda con le sue impostazioni.

Non verificato: l'ascolto reale (click, plugin con la sua finestra) va provato da te nell'app; il controllo headless conferma apertura e chiusura del player. Durante le misure il Mac era carico (mediaanalysisd al 270 %) e tre misure di blocco hanno superato i 400 ms; senza le modifiche della Fase 3 i tempi sono gli stessi (prova A/B), quindi non dipendono da questa fase.

## Fase 4: dock mode e finestra (fatta il 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Mini player separato stile Apple Music, dimensione fissa | Fatto | La striscia in basso non c'è più. Il mini player è una finestra a sé (460×132, fissa) accanto alla principale, che resta aperta: galleggia sopra le altre e su tutti gli Spazi, si trascina e ricorda la posizione. Nome, precedente / play-pausa / successivo (nella lista come è mostrata, selezionati anche lì; se qualcosa suonava, il nuovo suona), mini waveform (sinistro sopra, destro sotto; parte suonata colorata; un clic sposta il cursore e in stop non parte), tempo, master (mute e fader nei meter). Stesso motore del player principale. ⇧⌘D o il pulsante della toolbar lo aprono e chiudono. |
| 2 | Full screen, finestra grande con minimo, dock | Fatto | Minimo 1000×640, full screen di sistema, mini player. Una finestra lasciata a striscia dalla vecchia dock mode torna alla sua dimensione al primo avvio. |
| 3 | Ridimensionamento dell'interfaccia stile Finder, sidebar fissa | Fatto | Impostazioni ▸ General ▸ List and sidebar: dimensione del testo della lista (10–16 pt) e icone piccole o grandi, con le righe che seguono; icone della sidebar piccole, medie o grandi. La sidebar mantiene la larghezza quando la finestra cambia dimensione (verificato). |
| 4 | Ripartenza in dock | Fatto | Come hai scelto: l'app riparte sempre nella finestra; il mini player non si riapre da solo. |

Scelte fatte con te per la Fase 4: mini player insieme alla finestra; mini waveform con precedente/successivo; dimensione di testo e icone come le Opzioni Vista del Finder; ripartenza nella finestra.

Prestazioni: profilando il controllo headless ho trovato due sprechi e li ho tolti (l'albero delle cartelle della sidebar ricostruito a ogni disegno, 30–60 ms ogni volta; l'elenco dei plugin AU riletto a ogni apertura del player, ~50 ms). Le misure di blocco sono scese di circa 50 ms ma oscillano attorno al limite di 400 ms (310–410 ms su 96 319 suoni: in alcune esecuzioni tutte sotto, in altre due appena sopra), più dei ~250 ms misurati dopo la Fase 2. La causa della differenza non l'ho trovata (il profilo non mostra attese né un singolo punto pesante): da indagare.

## Fase 5: automatismi e Revisione (fatta il 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Scelta alla prima accensione, livelli | Fatto | Alla prima accensione (anche per te, che non avevi mai scelto) l'app chiede: Finder only, Basic analysis, Full analysis. Impostazioni ▸ Automation: livello per tutta l'app e per ogni cartella, e sotto gli interruttori uno per uno. In Finder only la Revisione sparisce dalla sidebar e non si fanno proposte né categorie automatiche. |
| 2 | Music sì/no dall'audio | Fatto | Classificatore di Apple (SoundAnalysis, sul Mac): ascolta qualche secondo (inizio, metà, verso la fine) dei suoni con tipo aperto (nessuno, ereditato o da rivedere). Da 50 % propone Music con quella certezza; il punteggio si conserva, si riascolta solo se il file cambia. Solo con Full analysis, sospendibile come l'analisi. Prova su file reali: brano 0,90, opera 0,55, rane 0,07, voce isolata 0,10. Gli altri tipi restano da nomi e cartelle. |
| 3 | Revisione | Fatto | Sostituisce Suggestions (in inglese "Review"). Sopra una soglia regolabile (85 %) un pulsante conferma tutto; sotto, blocchi per prefisso (ESM_) o per cartella (con le sottocartelle): Accept, Reject, Change (per i tipi), + Similar (stessa cartella o prefisso, mai sopra un tipo tuo né dove avevi detto no), Show. Contatore dei casi rimasti, chiudi e riprendi quando vuoi, Undo Last Block. Ogni decisione diventa una regola per quella cartella o prefisso: un no non si ripropone, un sì si propone ai nuovi suoni al 95 %. I suoni confermati aggiornano subito sidebar, categorie e icone. I 46 205 vecchi Effects aspettano qui in 172 blocchi da tenere come Sound design o cambiare. |
| 4 | Appoggiarsi ai Suggerimenti | Fatto | Stessa tabella `suggestions`; schema v14 aggiunge `sound_music` e `review_rules`. |
| 5 | Eliminare il Triage | Fatto | Tolti vista, pulsante, ⇧⌘T, menu, stringhe, README. Nell'elenco: `0`–`5` voto, `⌥0`–`⌥7` etichetta, `⌘S` stella, `⌘T` tag (foglio con i tag più usati), `⌘⌫` togli dalla libreria. Le lettere continuano a saltare ai nomi. |

Scelte fatte con te per la Fase 5: tre livelli come proposti; classificatore di Apple; "simili" per cartella e prefisso; tasti come il Triage.

Differenza da quanto concordato: l'analisi per Find Similar resta nel livello Basic e non solo in Full, perché il suo vettore viene dalla stessa lettura che misura la brillantezza: separarla non risparmierebbe nulla. Il livello Full aggiunge l'ascolto per Music.

Non fatto: l'audio propone solo "è Music"; un "non è Music" non abbassa le proposte venute dai nomi (si vede però la certezza bassa). Da provare a mano nell'app: la domanda iniziale, la finestra Review con il catalogo vero.

## Fase 6: NAS e salute (fatta il 26/10/2026, tranne il NAS)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Spostamento sul NAS col ricollegamento per contenuto; mappatura della radice per macchina | In sospeso (26/10: non implementare) | Non toccato. Spostare file tra due cartelle scansionate mantiene tutto (test "move between roots"). |
| 2 | Stato del volume in sidebar; cartelle irraggiungibili saltate; inode su SMB | Fatto, tranne SMB | Una cartella su un disco non collegato è in grigio con "Not connected" nella sidebar e in Library Health; la scansione la salta senza l'avviso di errore che compariva a ogni avvio, e nulla diventa mancante. Inode su SMB: in sospeso con il NAS. |
| 3 | Health Center | Fatto | "Library Health" nella sidebar con il numero di cose da guardare, e una riga nella barra di stato; nessuna finestra si apre da sola. Dentro: ultimo controllo (all'avvio o Check Now: quando, quante cartelle, quanto tempo, quali non collegate), cartelle con lo stato del disco, file mancanti (Show, Search a Folder…, Remove…), nuovi e cambiati/spostati da quando hai guardato l'ultima volta (Show, Mark as Seen). Le scansioni applicano subito ciò che trovano, come hai scelto; qui lo vedi. Schema v15: `changed_at`. |
| 4 | File mancanti: ricerca ricorsiva, salvataggio in blocco | Fatto | Search a Folder…: cerca in una cartella e in tutte le sottocartelle per nome e dimensione (e contenuto se noto) o per contenuto con altro nome; elenco dei trovati e Relocate All. Quelli fuori dalle cartelle della libreria sono contati ma non ricollegati. |
| 5 | Stati vuoti, notifiche | Fatto (campanella rinviata) | Il vuoto dice perché: catalogo in caricamento, disco non collegato, filtri che non lasciano nulla (Clear filters), ricerca senza risultati (Did you mean). Campanella: rinviata come hai scelto; la cronologia resta nel Log. |

Scelte fatte con te per la Fase 6: cambiamenti applicati subito e poi visti; voce con contatore senza finestre automatiche; campanella non ora.

## Fase 7: dopo la base (giro del 26/10/2026)

| # | Punto | Stato | Oggi |
|---|---|---|---|
| 1 | Lossless, qualità, duplicati, BPM, tonalità (Music) | Fatto | Analisi Music (livello Full, schema v16): BPM e tonalità (con Camelot) dal nome del file se li dice, altrimenti dall'audio; lossless vero o fatto da un lossy (taglio a "dirupo" sotto 19,5 kHz); clipping, offset DC, silenzi. Colonne BPM, Key, Quality; regole BPM e Key. Su 140 loop con BPM/tonalità nel nome: tempo giusto in ~2/3, tonalità giusta ~40 % e vicina (relativa/quinta) in gran parte del resto; il nome vince. Duplicati "stesso audio" (Library Health ▸ Find Duplicates): WAV e MP3 dello stesso stem trovati (somiglianza 1,000), edit diversi no; tiene il migliore, gli altri tolti dalla libreria (non dal disco). |
| 2 | Freesound opzionale | Fatto | Spento di default; credenziali e token nel Portachiavi; ricerca, anteprime, licenza e autore sempre visibili; download dell'anteprima o dell'originale (accesso OAuth dal browser); autore e licenza finiscono in Source e Licence. Non provato contro Freesound vero: servono le tue credenziali (callback soundfinder://freesound). |
| 3 | djay, stem, modifiche non distruttive, esportazione, rinomina in blocco, DAW sync, mixdown, binaurale | Fatto (per le parti scelte) | Fatti: rinomina in blocco (catalogo o disco, anteprima, annulla); mixdown multicanale (istruzione per suono, schema v17, Check con loudness/correlazione/perdita in mono, export) e binaurale (HRTF di Apple, angoli degli altoparlanti, A/B, export); anteprima a tempo con la DAW via MIDI clock e Ableton Link (Link 4.1.1 compilato nell'app, provato con due peer: 133 BPM letti); stem con Demucs installato a parte (provato con un Demucs finto: Demucs non è installato su questo Mac). Secondo giro: da djay solo la correzione di tempo e tonalità a mano (tap, ½, ×2, tonalità dalla lista; vince sull'analisi e non viene sovrascritta) e lo spostamento di tonalità in ascolto (semitoni, senza cambiare velocità né file); modifiche non distruttive: taglio, fade, guadagno, normalizzazione come ricetta nel catalogo (schema v18), con cronologia, ritorno all'originale e annulla; il player mostra e suona la versione modificata, Send to ed export la usano; formati di export WAV, AIFF, CAF, AAC, ALAC. Non scelti: brani compatibili, cue e loop, waveform colorata, ascolti, slice, varianti, riduzione del rumore. |
| 4 | Italiano | Fatto | L'interfaccia segue la lingua del Mac (inglese o italiano): 759 frasi tutte tradotte, compresi titoli dei tipi, automatismi, colonne, regole, barra di stato, errori. Restano in inglese le voci del Log già scritte (sono cronologia) e le nuove voci del Log (testo salvato nel catalogo). La lingua forzata in inglese delle versioni precedenti viene tolta dalle preferenze al primo avvio (vale dal successivo). |
| 5 | Database condiviso | Parcheggiato | — |

Scelte del secondo giro: correzione di tempo e tonalità; taglio, fade, gain; formati WAV, AIFF, CAF, AAC, ALAC; l'italiano segue il Mac.

Scelte fatte con te per la Fase 7: controlli Music, Freesound anche con originali, rinomina, stem con Demucs a parte, MIDI clock e Link, mixdown e binaurale; duplicati per audio uguale.

Trovati e corretti strada facendo: l'ascolto per Music (Fase 5) non partiva dopo un giro di analisi; un crash quando la lista diventava vuota sotto il mouse.

Prestazioni: in un controllo headless due misure di blocco della lista erano a 417–422 ms (limite 400); nell'ultimo, a fine secondo giro, tutte sotto i 400 ms. Oscillano attorno al limite: da guardare.

## Cose che esistono e il recap non nomina

Find Similar (somiglianza dal suono), ricerca in linguaggio naturale, preset di filtri, Hidden Clips, Match Loudness,
colonne di loudness, filtri a faccette, export, valutazioni ed etichette colorate, campi di registrazione e licenza, log
con annulla, cataloghi separati. Li tengo, salvo indicazione contraria.

## Risposte dell'utente del 26/10/2026 e cosa ne segue

1. **Tipi.** Quattro: Foley/Field, Sound design, Processed, Music. Tutti hanno le stesse caratteristiche e servono solo a classificare, tranne Music, che ha un trattamento diverso (lossless, qualità, duplicati, BPM, tonalità solo per Music). Processed = partito da una registrazione e poi processato (confermato). Resta "se è musicale vince Music".
2. **Categorie.** Due regole insieme: prefisso prima del primo "_" (`ESM_`, `FF_`) → categoria con quel nome, e CatID UCS → categoria UCS.
3. **Tipo per file.** Ogni file è unico: il tipo si dà anche al singolo file (la cartella dà il valore di partenza); un mp3 e lo stesso suono in wav sono due file distinti. (Lettura mia: se si intendeva il contrario, da correggere.)
4. **Migrazione dei tipi (v13).** Effects → Sound design, segnato "da rivedere"; l'importante è la differenza tra Sound design e Music. Cinema → Foley/Field direttamente (il recap segna "da rivedere" solo Effects). Musical → Music.
5. **NAS: in sospeso, non implementare.** Vale per: eliminazione dell'originale dopo lo spostamento, mappatura della radice per macchina, catalogo su cartella di rete (punti 5, 6 e 13). Restano nella Fase 6 come "da rivedere più tardi".
6. **Lista (playlist + smart collection).** I file si possono sempre mettere a mano: funziona come una playlist a tutti gli effetti; l'interruttore smart aggiunge le regole. Spento, restano solo i suoni messi a mano, senza "congelare" niente. (Confermato in Fase 2: "Manuali + regole".)
7. **Player.** La striscia panoramica appare solo con lo zoom. Non detto: se i canali stanno in una sola corsia; per ora una corsia per canale, da chiarire in Fase 3.
8. **Durate** come proposto (un decimale sotto i 10 s). **Sample Format** `44.1 · 24`. **Drag** tolto dal player. **Selezione multipla** in grigio scuro, blu solo per quella nel player. **Infografica** della barra di stato come proposta.

Ancora aperti: i livelli degli automatismi alla prima accensione (Solo Finder, Analisi base, Analisi completa); la ripartenza in dock mode dopo la chiusura; il punto 3 qui sopra (lettura mia).

## Da notare durante la Fase 1

- All'avvio con un disco esterno non montato compariva un avviso di errore ("Folder not found…") a ogni lancio: tolto in Fase 6 (stato "Not connected" in sidebar e in Library Health).
- La lista non ricorda più l'ordine tra un avvio e l'altro (il salvataggio automatico delle colonne lo faceva): i risultati partono ordinati per pertinenza; "Sort by Relevance" nel menu dell'intestazione ci torna.
- Le funzioni "Analizza" e "Find Similar" sul thread principale restano come prima (non toccate): Find Similar su 96 000 suoni costruisce l'indice al primo uso.

## Richieste del 26/10/2026 (19 punti dopo la Fase 7)

Fatti (compila, 946 controlli senza errori; non provati a mano nell'app vera):
menu del plug-in con Show/Bypass/Remove in fondo · barra di riduzione del limiter sotto il fader (da destra a
sinistra, 0–12 dB) · Freesound come voce della cartella *Online* (globo) nella sidebar, non più finestra, con tutte le
azioni e le impostazioni dal tasto destro; login in un foglio interno che prende il codice da solo (callback di
Freesound: `http://freesound.org/home/app_permissions/permission_granted/`) · player diviso: per Music Mono, Stems,
Tempo & Key, Trim (separato da Edit) e Loudness al posto di Normalize, Reverse, Binaural e Match, che per la musica non
agiscono · "Send to" → "Open in" · icone delle uscite e spunta su quella attiva · aggancio al centro dello slider
waveform/spettrogramma · canali separati con lo zoom verticale, nomi dei canali a sinistra · zoom orizzontale sotto la
waveform a destra, verticale sul lato destro · riga del player che non si sposta più mentre prepara la copia (punto 10,
causa probabile, da confermare) · mini player che diventa player grande a schermo intero, spettrogramma ad alta
risoluzione · doppio clic che fa sempre partire il suono · finestra Loudness (curva nel tempo, obiettivo, integrato,
range, true peak, PLR) · colonna unica BPM · Key · apertura e chiusura del player animate · fade di 60 ms sul mute ·
colonne di Music indipendenti dalle altre · librerie online (siti dentro l'app, download nella loro cartella e nel
catalogo con il sito come fonte) · meter più fluido.

Da chiarire: il "counter" del punto 15 (inteso come il pannello che si apre e chiude: se era un altro contatore, da
rifare); Trim separato solo per Music (per gli altri resta dentro Edit).

## Leggerezza e potenza (27/10/2026)

Fatto: solo Apple silicon (`ARCHS = arm64`); Impostazioni ▸ Prestazioni ▸ Potenza (Automatica, Efficiente, Bilanciata,
Massima: quanti file alla volta e su quali core, per analisi, ascolto della musica, analisi musicale e controlli delle
cartelle); controllo all'avvio a priorità bassa; motore audio in pausa 15 s dopo l'ultimo suono; modello del linguaggio
naturale caricato solo se la ricerca relativa è attiva; memoria liberata restituita al sistema dopo il controllo
all'avvio e quando l'app va in secondo piano. Misure (Release, copia da 96 000 suoni): CPU all'avvio 8,7 → 6,3 s;
a riposo ~0,2 %; memoria 447 → 378 MB. Il controllo headless ora aspetta fino a 5 s l'effetto dei tasti (sotto carico
un secondo non bastava).

Da fare in futuro: tenere in memoria solo le righe visibili della lista (oggi i 96 000 suoni stanno tutti in memoria,
circa 230 MB); i tre passaggi della lista oltre 400 ms (449–476 ms con il Mac molto carico).

## Conteggio utilizzi (27/10/2026)

Fatto: contano Open in (lista e player), trascinamento fuori dalla lista ed export, non gli ascolti (scelta
dell'utente). Colonna *Uses* con data dell'ultimo uso nel tooltip, ordinabile, regola *Uses* nelle liste smart; schema
v19 (`sound_uses`); due voci che si rivelano lo stesso file sommano gli usi. Non provato a mano.

## Libreria condivisa (27/10/2026)

Fatto secondo le risposte: solo con l'app aperta; librerie scelte una per una, con o senza download; tag, categorie e
liste scelte, in sola lettura; accesso con codice d'invito revocabile, uno per amico; collegamento da Tailscale o dalla
rete di casa (internet aperta rifiutata; la cifratura la fa Tailscale); sul Mac dell'amico la libreria compare sotto
Online, ascolto con cache di un giorno, download nella sua libreria con la fonte. Provato con server e client sullo
stesso Mac nei test (librerie private, download negati, inviti sbagliati, condivisione spenta); non provato tra due Mac
né via Tailscale.

## macOS 26 (27/10/2026)

Versione minima abbassata a macOS 26 (Tahoe) per il Mac dell'amico: il motore audio usa le chiamate di macOS 27 dove esistono e quelle precedenti su macOS 26. Compila e i test passano su macOS 27; il ramo per macOS 26 non è ancora stato provato su un Mac con macOS 26.

## Drive cloud (28/10/2026)

Fatto: cartelle di iCloud Drive, Google Drive, OneDrive, Dropbox e Box aggiunte come cartelle normali (si sceglie una
cartella precisa), icona cloud; i file "solo online" sono elencati e cercabili senza scaricarli, con una nuvoletta, e
l'analisi li salta finché non sono sul Mac (scelta dell'utente). Verificato su questo Mac in sola lettura: 113 file
audio solo online di iCloud scansionati, nessuno scaricato. Prossimi: pannello di import, poi banco di lavoro
(non distruttivo, con "stampa" delle modifiche sugli originali solo su richiesta; slate parlato come proposta).

## Pannello di import (28/10/2026)

Fatto: cartelle o file (anche più di uno, anche trascinati sulla sidebar); riepilogo (file, spazio, durata, formati, solo
online); file già in libreria per contenuto, lasciati fuori di default; file sospetti (vuoti, quasi vuoti, illeggibili);
destinazione: dove sono, copia o sposta in una cartella della libreria senza mai sovrascrivere (spostando su un altro
disco l'originale va nel Cestino); tipo per parte; tag, fonte, licenza, microfono e luogo per tutti. Il pulsante
"Importa e rivedi" arriva con il banco di lavoro. Non provato a mano.

## Banco di lavoro (28/10/2026)

Fatto secondo le scelte: non distruttivo finché non si "stampa"; controllo dei file (clip, livello basso, DC, silenzi,
take separate da silenzio); slate parlato con il riconoscimento vocale di Apple sul Mac, come proposta di titolo;
regioni (dai silenzi, taglio al cursore con S, dalla selezione), con nome e tieni/lascia; tieni K, scarta X (nascosto),
U da decidere; "Importa e rivedi" nel pannello di import, "Metti sul banco" nel menu della riga, voce Banco nella
sidebar con contatore. Stampa solo su richiesta: regioni in WAV 24 bit nuovi, modifiche dentro i file (originali nel
Cestino), scarti nel Cestino. Schema v20. Testato: catalogo, controllo, stampa (con un cestino di prova, non quello
vero); non provati a mano né il riconoscimento vocale né la vista del banco.

## Verso la beta (02/11/2026)

Fatto: commit di tutto il lavoro (da72a2a; Link non è nel commit); Ableton Link tolto, resta il MIDI clock (al suo posto
arriverà il Bridge); versione 0.9; pagina Scorciatoie con set SoundFinder, Ableton Live, DaVinci Resolve; guida nel menu
Aiuto; nomi per VoiceOver sui comandi principali; Sparkle integrato ma spento; report di crash dopo un blocco, con invio
via Mail solo su scelta.

Da fare: repository per le versioni, chiave di Sparkle e indirizzo per i crash; privacy e condizioni (aspettano nome di
chi pubblica, email, gratis o a pagamento); prestazioni (righe su richiesta, FSEvents, conteggi); AI da scegliere;
Bridge VST3 e Audio Unit, prima tempo poi audio. I tasti nei menu e la vista del banco non sono provati a mano.

## SoundFinder Bridge, passo 1 (02/11/2026)

Scritti: canale in memoria condivisa (`Bridge/shared/sf_bridge.h`, testato da `Tests/SyncTests`), sorgente di tempo
nell'app, plug-in VST3 e Audio Unit, finto host di prova, `Bridge/build.sh`. Non ancora compilati né provati i plug-in:
il controllo di sicurezza della sessione ha fermato il build; va lanciato a mano `Bridge/build.sh --test`. Nessuna prova
in una DAW. Passo 2 (audio nella traccia) da fare.

## SoundFinder Bridge, passo 2 (03/11/2026)

Fatto: il Bridge è uno strumento (VST3 Instrument|Sampler, Audio Unit `aumu`), senza ingresso audio, uscita stereo.
Quando c'è un Bridge nella DAW SoundFinder suona solo lì (scelta: "Solo nella DAW"), tornando alle casse del Mac pochi
secondi dopo che la DAW se ne va; tutti i Bridge del progetto suonano (scelta: "Tutti"). Il motore del player rende alla
frequenza della DAW, a passo col suo clock, circa 43 ms avanti, in un anello condiviso; il play sulla battuta cade sul
frame. Il menu dell'uscita lo mostra. Verificato: `Tests/run.sh` 1123 controlli, 0 errori (anello, sincronia, andata e
ritorno); finto host VST3 ALL OK (due istanze, stesso frame); `auval` AU VALIDATION SUCCEEDED. Non provato in una DAW
vera. REAPER con anticipative FX: va armata o monitorata la traccia.

## Prima prova in Logic e risposte (04/11/2026)

Provato dall'utente in Logic: il Bridge si carica, SoundFinder suona sulla sua traccia. Visti tre problemi:
1. **Passaggio non automatico** (si passava solo al primo play). Ora il plug-in, quando la DAW lo avvia o lo toglie,
   lo annuncia (notifica di sistema, non dal thread audio) e SoundFinder guarda subito, poi qualche volta per 5 s;
   guarda anche all'avvio. Nessun controllo periodico quando il Bridge non c'è. Test: "follow the bridge".
2. **Non perfettamente a tempo.** Nelle preferenze dell'app "Follow the DAW's Tempo" era spento e la sorgente del
   tempo su Off: in quel caso un suono parte quando lo si clicca, non sulla battuta. Da chiarire con l'utente (vedi
   sotto). Risposta dell'utente: il tempo della DAW si segue a mano (metronomo ▸ SoundFinder Bridge e "Follow the
   DAW's Tempo"), non da solo quando si suona nella DAW. Migliorato comunque il caso a tempo: la battuta si piazza con il beat e il frame della DAW (prima con
   l'ora, che oscilla con il thread audio della DAW: in prova fuori di oltre 5 ms con 4 ms di oscillazione, ora sul
   frame); se SoundFinder resta un attimo indietro recupera senza spostare ciò che suona. Il limiter aggiunge 2 ms
   (96 frame), il time stretch nulla: non compensati. Test: "bridge beat" (con il codice vecchio fallisce).
3. **Salto con il clic che non andava al secondo giusto**, sparito riaprendo l'app. Non riprodotto: test "bridge
   seek" (salto mentre suona nella DAW, anche dopo il passaggio dalle casse) passa. Da osservare.

Fatto inoltre: finestra minima del Bridge (VST3 e Audio Unit, inglese o italiano come il Mac): suona su questa
traccia / pronto / in attesa dell'audio della DAW, con frequenza, BPM, tempo in chiave e trasporto; `auval` trova la
vista Cocoa. Versione dei plug-in 0.9.1. Indirizzo per i crash: dragochristian@icloud.com. Privacy e condizioni in
`docs/legal/` (app gratuita, pubblicata da Christian Drago); manca il paese per la legge applicabile, da far
rivedere. Verificato: `Tests/run.sh` 1131 controlli, 0 errori; host VST3 ALL OK; AU VALIDATION SUCCEEDED; build
dell'app riuscita. Non provato in Logic.

Ancora da dare: repository per le versioni (serve un account GitHub con un repository; la chiave di Sparkle la genero
io quando c'è).

## Stanze, fase 1 (10/11/2026)

Il concetto è in `docs/proposta-stanze.md`. Fatto in questa fase:

- **Barra delle stanze** in basso: Import · Studio · Club · Cinema, una alla volta; clic destro per mostrare o
  nascondere Studio, Club e Cinema; al primo avvio "What do you do?"; l'app si riapre nell'ultima stanza. Nessuna
  scorciatoia (decisione).
- **Stanze come filtri per tipo**: Cinema = Foley/Field, Sound design, Processed; Studio = campioni Music; Club = brani
  Music. *All* accanto alla ricerca mostra tutto. I conteggi di stanza, Recently Added e Starred sono della stanza.
- **Brano o campione** (schema v21): proposta dai metadati (loop/one-shot nel file, artista e album, nomi, la durata solo
  come indizio), che colloca il suono finché non decidi; blocchi in Review (*Accept*, *Sample Instead* / *Track
  Instead*), e a mano dal menu della riga. Sul catalogo (copia): 6 552 brani del disco musica proposti come Track dai
  tag, all'86 % in media.
- **Import**: Arrived, To Classify, Review, Bench, Library Health, Missing Files, Hidden Clips, con cartelle e Online;
  Review e Library Health sono pagine.
- **Trovato e corretto in parte**: la lettura dei tag di mp3, m4a e flac non funzionava (0 titoli su circa 9 000 file).
  Ora si leggono artista, album, genere, titolo, commento e designer (risposta "leggi tutto" del 12/11/2026): il titolo
  compare nella colonna Name come per i WAV.
- Test: 1192 controlli, 0 errori; controllo senza finestra su una copia del catalogo: tutto ok, blocchi del main thread
  come prima (sotto 400 ms).

Non ancora: le colonne e le sidebar diverse per stanza, la condivisione per stanza con gli amici (deciso, ma è per
dopo), le funzioni di Studio e Club (fasi 2 e 3).

## Club, fase 2 (13/11/2026)

Risposte usate (proposte del 12/11, "continua a lavorare"): anno sì, etichetta discografica no, copertina letta dal
file e non salvata, compatibili entro ±6 % con metà e doppio, M3U con percorsi completi, XML per Rekordbox della lista
scelta.

- **Collezione**: anno (schema v22), colonne Artist, Album, Genre, Year con disposizione propria del Club; artista,
  album e genere nella ricerca (indice ricostruito); regole delle liste smart.
- **Browser** Generi → Artisti → Album in cima alla lista del Club.
- **Brani compatibili** (clic destro su un suono Music).
- **Esporta per software DJ** (clic destro su una lista): M3U o XML per Rekordbox.
- **Copertina e artista** nel player; per i FLAC lettura del blocco immagine (AVFoundation non la dà).
- **Crash del 13/11 corretto**: Find Similar si chiudeva sui due file "NaN.wav" (campioni non validi); ora l'analisi
  non produce NaN e i vettori non validi già salvati sono scartati.
- Test: 1252 controlli; i nuovi passano. I due test del Bridge (tempi al campione) falliscono mentre iZotope RX 11
  lavora al 50–100 % di CPU: alle 9:39 passavano e il codice audio non è cambiato. Rilanciati il 15/11 con RX chiuso:
  1252 controlli, 0 errori. Il controllo senza finestra dà gli
  stessi errori anche sulla versione del commit precedente, con lo stesso carico.
- Notato, non toccato: *Export…* di una lista smart esporta solo i suoni messi a mano, non quelli delle regole.

Restano chiavette ed eventi, da provare con le tue chiavette.

## Fasi 3 e 4 delle stanze (16/11/2026)

- **Studio**: strumento (18 voci) proposto dai nomi, italiano e inglese, e con l'analisi Full dall'ascolto
  (classificatore di Apple); in Review e a mano. Loop o one-shot, pack, browser, colonne Instrument e Pack; tonalità
  del progetto (i campioni si ascoltano trasposti, il file non cambia). Schema v23.
- **Cinema**: scena e take da iXML e dalla descrizione BWF; colonne, ricerca, regole.
- **Apple Intelligence** (disponibile su questo Mac): ricerca in linguaggio naturale con parole capite dal modello;
  "New Smart List from a Sentence…" con le regole controllate e mostrate nell'editor prima di salvare.
- **Non fatto: CLAP** (cerca dal suono): serve scaricare un modello di circa 150 MB; da decidere.
- Trovato e corretto durante la prova: "SD_" (sigla di un produttore) faceva diventare rullanti 5 224 campioni; le
  colonne nuove comparivano in una disposizione salvata prima che esistessero (e la prova le aveva salvate nelle tue
  preferenze: tolte, le tue preferenze sono come prima).
- Test: 1340 controlli, 0 errori. Controllo senza finestra: blocchi del main thread più lunghi di circa 20–40 ms
  rispetto al commit precedente (8–10 %, ogni suono porta qualche campo in più); con il carico di oggi tre misure
  superano di poco i 400 ms, anche il commit precedente è vicino al limite. Da guardare nel lavoro sulle prestazioni.

## Crash del 23/11/2026 e risposte

- **Crash dell'analisi musicale corretto**: un file a 8 kHz (`Gong.Wav`) fermava l'app, perché l'impronta per i
  duplicati cercava bande oltre la frequenza massima del file; ora quelle bande sono silenzio.
- **Campioni non validi** (NaN, infiniti o enormi, come nei due file "NaN.wav"): fermavano la stessa analisi se il file
  era di tipo Music, e la media NaN non si poteva salvare. Ora contano come silenzio.
- **Report di crash**: l'app proponeva anche quelli dei test (`SoundFinderTests-…`); ora solo i propri.
- **Termini d'uso**: legge italiana. Il testo va ancora fatto rivedere.
- **CLAP**: deciso sì, da costruire.
- Test: 1379 controlli, 0 errori; i file veri (`Gong.Wav`, i due `NaN.wav`) analizzati in sola lettura senza crash.

## CLAP (23/11/2026)

- **Fatto**: Impostazioni ▸ Automatismi ▸ Cerca dal suono (CLAP). *Scarica e attiva* scarica 158 MB (conversione Core ML
  `FinDIT-Studio/clapkit-coreml` a 8 bit e tokenizer di `laion/clap-htsat-unfused`, versioni fissate), controlla ogni
  file con la sua impronta SHA-256 e mette il modello al suo posto solo quando tutti i file sono giusti. Poi CLAP
  ascolta ogni suono una volta, dove l'analisi audio è attiva, come ultimo passo dell'analisi in sottofondo (in pausa
  con l'analisi); i punti stanno nella tabella `clap_vectors` (schema v24, 516 byte a suono).
- **Ricerca con le scintille**: conta anche come suonano i suoni (fino a 0,6 in più); **Find Similar** usa CLAP.
- **Misure** (154 suoni del catalogo con nomi chiari, 20 categorie): il suono più vicino è della stessa categoria nel
  71 % dei casi con CLAP, 38 % con le misure di prima; circa 20–35 ms a suono su questo Mac; confronto con 100 000 suoni
  in 5 ms; circa 700 MB di memoria con i due modelli caricati, liberati dopo 5 minuti senza uso.
- **Provato**: test (spettrogramma contro valori calcolati a parte, tokenizer, formato compatto, finestre, download
  verificato, catalogo, migrazione); download dell'app da Hugging Face con i file piccoli; il view model vero senza
  finestra su 40 suoni copiati (analisi, Find Similar, ricerca descrittiva, CLAP spento). **Non provato a mano** nella
  finestra: la pagina delle impostazioni e il download completo dall'app.
- In inglese: le frasi in italiano passano da Apple Intelligence; senza, CLAP riceve l'italiano e capisce meno.

## Richieste del 23/11/2026, fase 1: correzioni e ritocchi

- **BPM e chiave mancanti**: 4 770 brani (crucial_ssd, ALAC e mp3) erano segnati "illeggibili" da un'analisi fatta quando
  il disco o il permesso mancavano, e non venivano più riprovati; oggi si leggono. Ora i file falliti si riprovano una
  volta a ogni avvio dell'app. Altri 1 265 brani aspettavano solo l'analisi.
- **Ordinare il Club** per artista, album, genere e anno (e Studio per strumento e pack, Cinema per scena e take): le
  colonne non erano nell'elenco di quelle ordinabili.
- **Menu delle colonne** (tasto destro sui titoli): in alto le colonne della stanza, le altre in Musica, Descrizione,
  Suono, Registrazione e File.
- **Label**: colora tutta la riga; la colonna Label non c'è più.
- **Player**: resta aperto; "Nascondi automaticamente il player" (Impostazioni ▸ Generali e pulsante a destra della barra
  di stato) lo chiude 30 secondi dopo l'ultimo uso, come il Dock.
- **Loudness**: il cursore segue la riproduzione e i clic, anche a riproduzione ferma.
- **Slider**: doppio clic per tornare al valore di partenza (mix forma d'onda/spettrogramma, zoom, livello di Match
  Loudness, soglia di Review, fade, angoli del binaurale), come il fader.
- **Sidebar delle stanze**: niente "Recently Added" (in Import resta "Arrivati"); sotto la stanza, "All Sounds" con
  tutti i suoni di ogni stanza.
- **Plug-in**: si sceglie per tipo (EQ, Dinamica, Riverbero, Misuratori e analisi…; su questo Mac 25 effetti su 199
  dichiarano un tipo, gli altri si riconoscono dal nome; 55 restano in Altro, quasi tutti strumenti creativi) o per
  marca; appena scelto apre la sua finestra.
- **Online**: Spotify, SoundCloud, YouTube Music, Apple Music, BandLab (Club), Splice (Studio), Artlist e Adobe Stock
  Audio (Cinema e Club), Envato (ovunque), aggiunti una volta come siti; le loro API sono chiuse o a pagamento. Se si
  ascoltano dentro l'app (protezione dell'audio di Spotify e Apple Music) è da provare.
- Test: 1473 controlli, 0 errori. Non provato a mano nella finestra.
- **Da fare**: fase 2 statistiche nella finestra Loudness; fase 3 scheda Info dei brani; fase 4 genere, anno e
  copertina da Apple e Discogs; fase 5 Import (da rivedere insieme prima); fase 6 compatibilità con i lettori DJ.

## Fase 2: statistiche nella finestra Loudness (23/11/2026)

- Accanto al grafico, la tabella **Statistiche** come quella di RX, una colonna per canale: livello true peak, livello
  di picco, RMS massimo e minimo (su 50 ms) e totale, campioni forse clippati (da −0,001 dBFS in su), DC offset; poi
  loudness momentary e short-term massime, integrata e LRA. La lampadina accanto a un valore porta il cursore dove si
  trova. Misurata nella stessa lettura del file della loudness (`WaveformStatistics`).
- RMS: un'onda quadra a fondo scala è 0 dB, un seno −3 dB. Se RX è impostato su AES-17 mostra i valori RMS 3 dB più
  alti: da confrontare con un tuo file.
- Test: 1485 controlli, 0 errori (seno a metà scala con un tratto a fondo scala, DC costante, true peak tra i
  campioni, suono più corto di 50 ms, silenzio). Non provato a mano nella finestra.

## Fase 3: scheda Informazioni (23/11/2026)

- **Informazioni** (⌘I, menu File, menu ⋯ o tasto destro; uno o più suoni), come in Apple Music: *Dettagli* per la
  musica (titolo, artista, album, genere con i generi già nella libreria, anno, BPM, chiave), *Descrizione* (designer,
  parole chiave, descrizione) e, per un solo suono, *Fonte e licenza*, *Registrazione* e *File* (dove si trova,
  formato, durata, dimensione, date). Con più suoni i campi diversi mostrano "Misti" e si scrivono solo i campi
  cambiati, su tutti. Prende il posto di "Edit Metadata…".
- Una nuova scansione ora mantiene anche artista, album, genere e anno impostati a mano (prima li riscriveva dal file);
  "Ripristina dal file" li riporta a quelli del file. Il file audio non viene mai modificato.
- La copertina si vede in alto quando il file ne ha una; cambiarla arriva con la fase 4 (copertine da Apple).
- Test: 1495 controlli, 0 errori. Non provato a mano nella finestra.

## Fase 4: genere, anno, album e copertina da internet (23/11/2026)

- **Impostazioni ▸ Automatismi ▸ Informazioni dei brani da internet** (spento all'inizio): per i brani del Club con un
  artista a cui mancano genere, anno, album o copertina. Una domanda per album (o per brano, se non ha album): sulla
  tua libreria circa 1.400 domande invece di 7.700 brani, una ogni 3 secondi (il limite di Apple), quindi circa 75
  minuti. Si ferma con la Pausa dell'analisi.
- Fonti: ricerca iTunes di Apple (gratuita, senza account, negozio americano quindi generi in inglese) e, con il tuo
  token personale, Discogs. Si inviano solo l'artista e il nome dell'album o del brano. Con entrambe: genere dallo
  stile di Discogs (Deep House invece di Dance), anno da Discogs (uscita originale), album e copertina da Apple
  (600 pixel). Se il file ha già una copertina non se ne cerca un'altra.
- Ciò che viene trovato va in **Revisione** come proposte, solo per i campi che mancano; una corrispondenza esatta è al
  95 %, quindi si conferma insieme alle altre sicure. Le copertine proposte si vedono come miniatura. Accettare si può
  annullare e una nuova scansione lo mantiene. I file audio non vengono mai modificati.
- Ogni brano si cerca una volta; "Cerca di nuovo per ogni brano" ricomincia (per esempio dopo aver messo il token
  Discogs). Un token sbagliato o un blocco di rete fermano la ricerca e lo scrivono nel registro.
- **Informazioni** ▸ *Copertina*: "Scegli immagine…" (o trascina un'immagine sul riquadro) e "Usa quella del file".
  Le copertine stanno nella cartella Covers accanto al catalogo. Il player le mostra.
- Catalogo alla versione 25 (copertina conservata, brani già cercati).
- Non deciso: le compilation ("Various Artists") si cercano per artista + album e spesso non si trovano.
- Test: 1564 controlli, 0 errori. Non provato a mano nella finestra e senza richieste vere a Discogs (serve il tuo token).

## Fase 5: Import come interfaccia sua, decisioni (23/11/2026)

Rivista insieme prima di costruirla, come chiesto ("import non deve essere un elenco come studio, club e cinema ma
proprio un interfaccia diversa"). Scelte:

- **Forma: scrivania.** Una zona dove trascinare cartelle o file (con Scegli cartella… e Scegli file…), riquadri con i
  conteggi (Arrivati, Da classificare, Revisione, Banco, Salute; File mancanti solo se ce ne sono) e le ultime
  importazioni. Un clic su un riquadro apre la sua pagina dentro Import, con un pulsante per tornare alla scrivania.
- **Anteprima dentro la pagina**: quella che oggi è una finestra (dove vanno i file, copia o sposta, doppioni, problemi,
  tipo di ogni parte) prende il posto della scrivania finché non confermi.
- **Da classificare resta un elenco** come ora (selezione multipla e menu Tipo).
- **Aggiunte**: avviso quando colleghi la scheda di un registratore o una chiavetta con audio nuovo (con Importa), e
  storico delle importazioni (quando, da dove, quanti suoni, in quale stanza; un clic li mostra).

Costruita il 24/11/2026:
- In Import non c'è più la barra laterale (il pulsante della barra laterale la mostra ancora): c'è la **scrivania** con
  la zona dove trascinare o "Scegli cartelle o file…", le schede e chiavette con audio nuovo, i riquadri (Arrivati, Da
  classificare, Revisione, Banco, Salute; File mancanti e Clip nascosti solo se ce ne sono) e le **ultime
  importazioni** (quando, cosa, da dove, in quale stanza sono andati i suoni; un clic li elenca). Un riquadro apre la
  sua pagina dentro Import; "Scrivania" nella barra degli strumenti torna indietro.
- L'**anteprima** dell'importazione prende il posto della scrivania (da un'altra stanza la finestra passa a Import).
- **Schede e chiavette**: quando colleghi un disco rimovibile o espellibile, i file audio che la libreria non ha (stesso
  nome e dimensione) vengono contati; la scrivania li propone con "Importa…" o "Ignora", e un pallino su Import nella
  barra delle stanze lo segnala. I dischi con dentro una cartella della libreria sono esclusi (il tuo crucial_ssd), e su
  un disco grande si guardano solo i primi 20.000 elementi. "Ignora" vale finché non la ricolleghi.
- Catalogo alla versione 26 (storico delle importazioni).
- Provato senza finestra su una copia del catalogo: la scrivania si disegna, lo storico elenca i suoi suoni, "Scrivania"
  torna indietro, l'anteprima si apre dentro Import e dopo la conferma si torna alla scrivania. Non provato con una
  scheda vera (non ho potuto montare un'immagine disco di prova) e non provato a mano nella finestra.
- Trovato e non toccato: importare una cartella sotto /tmp o /var registra 0 suoni ("Imported 0 sounds"), perché il
  percorso scritto dalla scansione è /private/tmp; le tue cartelle non sono lì.

## Fase 6: compatibilità con i lettori DJ (24/11/2026)

- Nel Club, il pulsante **Lettori** sopra l'elenco: spunti i lettori su cui suonerai (Pioneer DJ CDJ-3000, CDJ-2000NXS2,
  CDJ-2000NXS, CDJ-900NXS, CDJ-2000, CDJ-900, XDJ-1000MK2, XDJ-1000, XDJ-700, OPUS-QUAD, XDJ-XZ, XDJ-RX3, XDJ-RX2,
  XDJ-RR, XDJ-RX; Denon DJ SC6000/SC6000M e gli altri lettori Engine).
- La colonna **Lettori** mostra ✓ verde se tutti suonano il brano, ✕ rosso (con quanti non possono) se no; il tooltip
  dice quale e perché: formato (FLAC e Apple Lossless non li leggono i lettori vecchi), frequenza (88,2/96 kHz solo
  CDJ-3000, CDJ-2000NXS2 e OPUS-QUAD; fino a 192 kHz sugli Engine; 22,05 kHz su nessuno), bit (16 o 24; 32 sugli
  Engine).
- **Controlla per i lettori…** fa il conto per tutto l'elenco mostrato e guarda i dischi collegati: APFS o NTFS non li
  legge nessuno; exFAT solo CDJ-3000, OPUS-QUAD, XDJ-XZ, XDJ-RX3 e gli Engine; Mac OS esteso non gli Engine tranne
  SC6000. Suggerisce MS-DOS (FAT), che leggono tutti.
- Fonti: manuali Pioneer (tabella github.com/joeselway/Pioneer-DJ-File-Formats), pagine specifiche ufficiali di CDJ-3000
  e CDJ-2000NXS2, pagina "USB export" di rekordbox (file system), guida SC6000/SC5000 Engine e articolo Denon su HFS+.
  Si assume il firmware più recente (FLAC sull'XDJ-XZ dal 2019).
- Lasciati fuori perché non ho trovato i dati ufficiali: CDJ-3000X, XDJ-AZ, OMNIS-DUO.
- Per distinguere AAC da Apple Lossless nei .m4a la scansione ora legge anche la profondità in bit di ALAC e FLAC: alla
  prossima scansione ogni file viene riletto una volta (può durare un po'). Fino ad allora un .m4a conta come AAC.
- Sulla tua libreria (7.745 brani): 542 FLAC non li suonano i lettori senza FLAC (CDJ-2000NXS, CDJ-900NXS, XDJ-RX2…);
  i WAV sono a 44,1 o 48 kHz, quindi vanno bene ovunque; quanti dei 5.061 .m4a sono Apple Lossless si saprà dopo la
  scansione.
- Test: 1617 controlli, 0 errori. Non provato a mano nella finestra né con una chiavetta vera.

