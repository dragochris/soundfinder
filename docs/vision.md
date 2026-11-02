# SoundFinder — documento di visione

Testo fornito dall'autore del progetto (17 ottobre 2026). La roadmap che ne deriva e lo stato di avanzamento sono in
`docs/roadmap.md`.

## 0. Principio guida: scelta e libertà

Tutto il programma si basa sulla libertà dell'utente. Ne derivano regole di progetto valide per ogni funzione:

- Nessuna automazione è obbligatoria. Classificazione, tag automatici, analisi, mappa 2D, rilevamento duplicati e controllo qualità sono attivabili e disattivabili, a livello globale e per singola libreria.
- L'app propone, l'utente decide. Ogni suggerimento (tipo di file, tag, categoria, rinomina) resta in sospeso finché non viene confermato. Nessuna azione sul disco avviene senza un'anteprima e una conferma esplicita, senza però farlo diventare noioso: con 100 mila file non si può scegliere il tag di tutto a mano.
- I file originali non vengono mai modificati, salvo una scelta esplicita e annullabile.
- Nessuna struttura imposta. L'utente può usare cartelle, tag, raccolte, categorie UCS o niente di tutto questo. Ogni schema (tipi, categorie, modelli di rinomina) è personalizzabile.
- Importazione flessibile. Si può importare senza analizzare e analizzare in un secondo momento, in blocco o file per file.
- Tutto offline. Nessun dato audio esce dal computer. È un vantaggio da comunicare.

## 1. Obiettivo

Applicazione per macOS per gestire grandi librerie di suoni (cinema, effetti, musica) con un approccio a catalogo non distruttivo, simile a Lightroom. Tutte le modifiche, i metadati e le raccolte vivono nel catalogo, che è esportabile.

## 2. Architettura generale

- Catalogo SQLite con FTS5 per la ricerca testuale.
- Più librerie o cataloghi separati.
- File originali referenziati tramite percorso, con ricollegamento in caso di file spostati o mancanti.
- Anteprime in cache (waveform e spettrogramma) per scorrere liste con decine di migliaia di righe senza ritardi.
- Interfaccia SwiftUI, con NSTableView o NSCollectionView per le liste molto grandi.
- Elaborazione pesante in background, importazione incrementale, coda con priorità bassa e ripresa dopo la chiusura.
- Servizio XPC separato per modelli e plugin, così un crash non blocca l'interfaccia.
- Livello di astrazione per i modelli (embedding, classificazione, trascrizione), per poter cambiare modello senza toccare il resto.
- Versionamento dello schema del database per le migrazioni future.

## 3. Importazione

- Prima dell'importazione, finestra di smistamento in tre tipi: Cinema (ambienti, foley, registrazioni sul campo), Effetti (sound design), Musicale (loop, one-shot, brani, stem).
- Proposta automatica del tipo con conferma o correzione manuale, ignorabile.
- La pipeline di analisi cambia in base al tipo (BPM, tonalità e funzioni da DJ solo per il musicale).
- Cartelle sorvegliate (FSEvents) per importare automaticamente i nuovi file.
- Lettura dei metadati esistenti (BWF, iXML, ID3).
- Opzione "importa senza analizzare".

## 4. Analisi audio

- Durata, formato, frequenza di campionamento, profondità in bit, canali e layout dei canali.
- Loudness (LUFS), picco, gamma dinamica.
- Caratteristiche spettrali (centroide, larghezza di banda, energia per bande).
- BPM e tonalità (musicale).
- Embedding audio per la somiglianza.
- Impronta acustica per i duplicati.
- Verifica della qualità reale del file (funzione tipo Spectro): analisi dello spettro per capire se un file lossless (WAV, AIFF, FLAC) è davvero lossless oppure deriva da un formato compresso (MP3, AAC), riconoscibile da tagli netti in alta frequenza (ad esempio intorno ai 16 kHz) e da altre tracce tipiche. Risultato mostrato come etichetta con grado di confidenza, mai come verdetto assoluto. Utile anche per rilevare upsampling e bit depth gonfiata.

## 5. Controllo qualità automatico

- Rilevamento di clipping, silenzi, rumore di fondo, DC offset, problemi di fase e compatibilità mono.
- Verifica di integrità con checksum, e avviso se un file su disco è cambiato.
- Segnalazione dei file difettosi con un'etichetta, senza cancellarli.

## 6. Uscita audio, master e plugin

**Uscita master**

- Controllo del volume di uscita come il master di un programma audio: fader con indicatore di livello (picco e LUFS), pulsante di silenziamento, scelta del dispositivo di uscita.
- Il master agisce sull'ascolto. Per l'esportazione l'utente sceglie se applicarlo o no.
- Limitatore di sicurezza opzionale, per proteggere l'ascolto dai picchi.

**Slot per plugin: solo 2 effetti**

- Due slot di inserimento in serie sul master, nei quali caricare effetti già installati sul Mac, con possibilità di bypass singolo e globale.
- Formati: Audio Unit (AU) in modo nativo e VST3. Il VST2 è ormai un formato dismesso e non più distribuibile, quindi va escluso o trattato come caso a parte. Da verificare la licenza attuale dell'SDK VST3.
- Scansione e validazione dei plugin installati, con elenco dei plugin compatibili e dei rifiutati.
- Esecuzione in processo separato (sandbox), con gestione di crash e blocchi: se un plugin cade, l'app continua e lo slot viene disattivato.
- Compatibilità con Apple Silicon: i plugin solo Intel possono richiedere soluzioni dedicate o essere esclusi.
- Apertura dell'interfaccia grafica del plugin, salvataggio e richiamo dei preset, stato dei plugin salvato nel catalogo (per libreria o per sessione).
- Compensazione della latenza e gestione dei plugin che introducono ritardo.

## 7. Mixdown multicanale e ascolto binaurale

**Mixdown di sample multicanale**

- Lettura di file mono, stereo, multi-mono, 5.1, 7.1, formati immersivi (ad esempio 7.1.4) e ambisonics, compresi i file WAV polifonici.
- Mixdown verso mono, stereo o altri layout, con matrici di conversione standard (ad esempio quelle ITU per 5.1 verso stereo) e matrice personalizzabile.
- Per ogni canale: guadagno, silenziamento, solo, inversione di fase e assegnazione a una destinazione.
- Gestione del canale LFE (incluso o escluso, con guadagno dedicato).
- Controllo di compatibilità mono e di cancellazioni di fase dopo il mixdown, e ricalcolo del loudness del risultato.
- Tutto non distruttivo: il mixdown è un'istruzione nel catalogo, esportabile come file renderizzato.

**Ascolto in binaurale**

- Rendering binaurale in cuffia di file stereo, multicanale e ambisonics, tramite HRTF.
- Opzioni tecniche da valutare: AVAudioEnvironmentNode con rendering HRTF di Apple, framework PHASE, oppure HRTF in formato SOFA con una libreria dedicata (ad esempio libmysofa) per profili personalizzati.
- "Altoparlanti virtuali": ogni canale di un 5.1 o 7.1 viene posizionato in una stanza virtuale, con angoli regolabili.
- Controlli di posizione, distanza e ampiezza per i suoni mono o a oggetto.
- Tracciamento della testa opzionale (ad esempio con le cuffie compatibili supportate dal sistema).
- Esportazione del risultato binaurale come file stereo.
- Avviso che l'effetto è pensato per le cuffie, e interruttore per confronto rapido A/B con l'ascolto normale.
- Il master e i due plugin agiscono in modo definito e dichiarato: da decidere se prima o dopo il rendering binaurale (consigliato: plugin prima, master dopo).

## 8. Anteprima sincronizzata con la DAW

- Due pulsanti indipendenti: sincronizza il tempo e uniforma il volume.
- Time-stretch e pitch-shift in tempo reale verso il BPM e la tonalità del progetto (Rubber Band oppure AVAudioUnitTimePitch).
- Uniformazione del volume su un riferimento in LUFS (più fedele all'ascolto rispetto al picco in dB).
- Il tempo del progetto arriva tramite Ableton Link, MIDI clock o plugin AU/VST3 (da valutare). Il volume della DAW non viene letto: il riferimento è impostato dall'utente.
- Anteprima istantanea con precaricamento dell'inizio del file e scorrimento sulla waveform.
- Confronto A/B tra due suoni con volume allineato.

## 9. Ricerca e organizzazione

- Ricerca testuale veloce con operatori e filtri a faccette con conteggi.
- Tag gerarchici, stelle, etichette a colori.
- Raccolte manuali e raccolte dinamiche con regole salvate: durata, loudness, caratteristiche spettrali (centroide, distribuzione delle frequenze), BPM, tonalità, tipo, tag, formato, qualità, canali.
- Modalità "triage" da tastiera per valutare e taggare rapidamente raffiche di file.
- Carrello o lista di progetto per raccogliere i suoni di un lavoro ed esportarli insieme.
- Standard UCS (Universal Category System) per categoria e sottocategoria, compatibile con Soundly e Soundminer.
- Campi di licenza e provenienza: fonte, autore, licenza, scadenza.
- Metadati di registrazione: microfono, luogo (con mappa), data, attrezzatura.

## 10. Funzioni intelligenti (tutte opzionali e locali)

- Ricerca per somiglianza: dato un suono di riferimento, elenco ordinato per vicinanza timbrica (sqlite-vec o indice HNSW).
- Mappa 2D: embedding proiettati con UMAP, con zoom, anteprima al passaggio del mouse e selezione a lazo, aggiornamento incrementale.
- Classificazione automatica ("pioggia", "passi", "porta") con CLAP, YAMNet o PANNs tramite Core ML, oppure con SoundAnalysis di Apple.
- Auto-tagging con conferma manuale: tag "in sospeso" con grado di confidenza.
- Ricerca testo-suono con CLAP ("pioggia leggera su lamiera").
- Ricerca per imitazione con microfono o voce.
- Trascrizione del parlato con Whisper, con ricerca per parole dette.
- Ricerca in linguaggio naturale ("suoni scuri sotto i 3 secondi") tradotta in filtri, tramite Foundation Models di Apple o un LLM locale (MLX, llama.cpp).
- Ogni risultato salva modello e versione che lo ha prodotto, per sapere cosa ricalcolare quando il modello cambia.

## 11. Parte musicale (ispirata a djay)

- Analisi di BPM e griglia dei battiti (beatgrid) con correzione manuale.
- Tonalità con notazione musicale e ruota Camelot o notazione Open Key.
- Suggerimento di brani compatibili per tonalità e tempo (mixaggio armonico).
- Punti cue, loop e salto rapido a sezioni del brano.
- Waveform colorata per frequenze.
- Separazione degli stem (modelli tipo Demucs) in modo non distruttivo.
- Playlist e raccolte intelligenti, valutazioni, contatore di ascolti e cronologia.
- Modifica di tempo e tonalità in anteprima senza alterare il file.

## 12. Editing e preparazione (non distruttivi)

- Ritaglio, fade, gain, normalizzazione, salvati come istruzioni nel catalogo.
- Rilevamento dei transienti e suddivisione automatica in slice (one-shot e batterie).
- Rilevamento di loop e dei punti di taglio migliori.
- Riduzione del rumore.
- Generazione di varianti con piccole variazioni casuali di pitch, tempo e filtro, utili nei giochi per evitare ripetizioni.
- Cronologia delle modifiche e ripristino all'originale.
- Esportazione renderizzata in più formati e trascinamento diretto verso la DAW.

## 13. Duplicati

- Hash del file per i duplicati esatti.
- Impronta acustica (Chromaprint) e similarità degli embedding per i quasi uguali.
- Schermata di revisione prima di qualsiasi azione.

## 14. Rinomina in blocco

- Modelli con variabili: data, categoria UCS, tag, numero progressivo, durata, BPM, tonalità, canali e altre.
- Anteprima dei nomi prima di applicare.
- Rinomina solo nel catalogo (nome visualizzato) oppure anche sul disco, con annullamento.

## 15. Log e cronologia di utilizzo

- Registro delle operazioni: importazioni, analisi, modifiche, rinomine, esportazioni, spostamenti, con data e risultato.
- Cronologia d'uso dei suoni: quando e in quale progetto o lista sono stati usati, conteggio, filtro "mai usato" e "usato di recente".
- Annullamento delle operazioni più recenti dove possibile.
- Registro degli errori (file mancanti, plugin che hanno fallito, analisi interrotte), consultabile ed esportabile.
- Possibilità di cancellare o disattivare la cronologia, coerente con il principio di libertà e privacy.

## 16. Esportazione della libreria

- Pacchetto portabile con catalogo, modifiche, tag, raccolte, anteprime, impostazioni di mixdown e binaurale, e opzionalmente i file audio.
- Percorsi relativi per spostare la libreria tra computer.
- Opzione di scrivere i metadati nei file o in file accessori (sidecar), per ricostruire il catalogo.
- Preset dei plugin inclusi come riferimenti (non i plugin stessi).

## 17. Integrazione con macOS

- Quick Look, Spotlight, Comandi rapidi, AppleScript.
- Sincronizzazione opzionale del catalogo (non dei file audio) con iCloud.

## 18. Riferimenti da studiare

- Soundminer e Soundly: database, ricerca, metadati, UCS.
- Splice e Loopcloud: anteprima sincronizzata.
- XO e Sononym: mappa 2D e similarità.
- Adobe Bridge e Lightroom: filtri, raccolte, modifiche non distruttive.
- Photo Mechanic: velocità di selezione.
- digiKam (open source): duplicati, tag gerarchici, database multipli.
- djay: gestione musicale, tonalità, stem, cronologia.
- Spectro: verifica della qualità reale dei file.

## 19. Domande aperte

Risposte decise il 17 ottobre 2026 (vedi `docs/roadmap.md`).

- Dimensione prevista della libreria: fino a circa 100 mila file.
- Modello per gli embedding (CLAP o altro) e conversione in Core ML.
- App autonoma, plugin, o entrambi, per la sincronizzazione con la DAW.
- Requisiti minimi di macOS e hardware (Apple Silicon, memoria) per i modelli più pesanti.
- Hosting di plugin: solo Audio Unit nella prima versione.
- Scelta del motore binaurale (Apple o HRTF SOFA personalizzati) e supporto al tracciamento della testa.
- Formati multicanale e immersivi da supportare nella prima versione.
- Licenze: uso personale per ora.
- Modalità di distribuzione dei modelli (download al primo avvio per contenere le dimensioni dell'app).

## 20. Fasi di sviluppo suggerite

1. Base: catalogo, importazione, analisi di base, ricerca, tag, raccolte, anteprima, master di uscita.
2. Audio avanzato: anteprima sincronizzata, due slot plugin, mixdown multicanale, binaurale.
3. Intelligenza locale: embedding, somiglianza, mappa 2D, classificazione, auto-tagging, ricerca testo-suono.
4. Musicale e qualità: funzioni da djay, stem, verifica lossless, controllo qualità, duplicati.
5. Rifinitura: modifiche non distruttive complete, esportazione, log e cronologia, integrazione con macOS.
