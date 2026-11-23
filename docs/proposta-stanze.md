# Le stanze: concetto (10/11/2026)

Questo documento sostituisce la prima proposta. Le voci **decise** vengono dalle tue risposte del 10/11/2026; quelle
marcate **da confermare** sono proposte, non decisioni. Le domande aperte sono in fondo.

## L'idea

SoundFinder funziona come DaVinci Resolve: **un solo catalogo e quattro stanze**, in una barra in basso, una alla
volta. Ogni stanza è un mestiere, con i suoi strumenti, ma i suoni, i tag, le liste e le analisi sono gli stessi
ovunque. I file non si spostano mai.

Le stanze sono **i tipi di suono trasformati in luoghi**: un suono entra da Import, e il suo tipo decide in quale
stanza vive. Ogni stanza mostra i suoni dei suoi tipi, con un interruttore *All* per vederli tutti: nessun suono
sparisce. Se un suono sta nella stanza sbagliata, gli cambi il tipo e si sposta.

## Le quattro stanze (deciso)

**Import · Studio · Club · Cinema**

| Stanza | Per chi | Riferimento (funzioni, non interfaccia) |
|---|---|---|
| **Import** | tutti: è l'ingresso | quello che SoundFinder fa già, riunito in un posto |
| **Studio** | produzione: campioni, loop, kit | Splice |
| **Club** | DJ: brani | Rekordbox |
| **Cinema** | postproduzione per il cinema, separata da tutto il resto | Soundly (SoundFinder com'è oggi) |

Il tema è quello di un edificio dell'audio: studio, club, cinema. "Import" resta il nome **per ora**.

### Quali tipi vanno in quale stanza (deciso)

I tipi restano quattro (Foley/Field, Sound design, Processed, Music). Per dividere Studio e Club, Music si divide in
**brano** e **campione** (deciso): lo propone l'app e lo confermi tu in Import. La proposta si basa sui **metadati**
(deciso, 10/11/2026): l'informazione di loop o one-shot nel file, poi artista e album, poi i nomi; la durata è solo un
indizio debole, non una soglia assoluta.

| Stanza | Tipi mostrati |
|---|---|
| Studio | Music: campioni |
| Club | Music: brani |
| Cinema | Foley/Field, Sound design, Processed |

Ogni tipo sta in una stanza sola; *All* li mostra tutti.

## Cosa c'è in ogni stanza

### Import: l'ingresso

Quasi tutto c'è già, ma oggi è sparso tra la toolbar, la sidebar e Library Health. Qui diventa una pagina sola.

- **C'è già:**
  - il foglio di Import: cosa c'è dentro, doppioni, file sospetti; catalogare dove sono, copiare o spostare; tipo,
    tag, fonte, licenza, microfono, luogo;
  - cartelle sorvegliate e drive cloud;
  - i download da Freesound, Online e dalla libreria condivisa;
  - la coda delle analisi;
  - **Review**: proposte di tipo, UCS e prefisso;
  - **Bench**: controllo, ciak parlato, riprese, Keep/Discard, Print;
  - rinomina in blocco, Library Health.
- **Review e Bench si aprono solo da Import** (deciso, 10/11/2026).
- **Da fare:**
  - un'area **Arrivati**, con i suoni nuovi e la stanza in cui andranno;
  - la conferma di brano o campione per Music.

### Studio: campioni e loop

- **C'è già:** BPM e tonalità, ascolto a tempo con la DAW (Bridge e "segui il tempo"), spostamento di tonalità in
  anteprima, stem con Demucs, simili, Bridge verso la DAW.
- **Da fare:**
  - tag **strumento** (kick, snare, basso, pad…), proposto dall'AI;
  - filtro **loop / one-shot**;
  - raggruppamento per **pack o kit**;
  - ascolto nella **tonalità del progetto**.

### Club: brani

- **C'è già:** liste e liste smart (le playlist e le playlist intelligenti), tag, valutazioni ed etichette (My Tag,
  rating, colori), analisi di BPM e tonalità, doppioni, cronologia degli usi.
- **Da fare:**
  - **la collezione musicale**: artista, album, genere, anno, etichetta, commento e copertina, letti dai tag del
    file (ID3, MP4, FLAC); i file non si toccano;
  - un browser a colonne **Genere → Artista → Album**;
  - tonalità in notazione **Camelot** (8A, 9B…);
  - **brani compatibili**: tonalità e BPM vicini al brano scelto (deciso);
  - **chiavette ed eventi** (sezione qui sotto);
  - esportazione in **XML per Rekordbox** (il primo, deciso) e **M3U**.
- **Restano al software DJ:** griglie, hot cue e loop di performance. Eventi e generi sono liste.

### Club: chiavette ed eventi

Il DJ suona in **tutti e tre i modi**: CDJ (passando da Rekordbox), controller e computer. **Una chiavetta porta più
eventi.** **Il nome della chiavetta resta generico**: si lavora con i nomi delle cartelle dentro. (Deciso, 10/11/2026.)

**La chiavetta**
- SoundFinder la riconosce dall'identificatore del disco, che resta uguale se la rinomini o la attacchi a un altro
  Mac. Sulla chiavetta non scrive niente per riconoscerla. Se la riformatti, riconosce i brani dal contenuto e chiede
  "Sembra la chiavetta *DJ 2* riformattata: è lei?".
- Il nome è quello del disco, generico come vuoi tu. In SoundFinder puoi darle un colore e una nota; l'etichetta
  sul disco non la tocca.
- Mostra capienza, spazio libero, ultima volta collegata, e il contenuto catalogato anche quando è staccata.
- Non serve dire se una chiavetta è "per evento" o "fissa": una chiavetta per genere è solo una chiavetta con
  cartelle di genere.

**L'evento**
- È una lista con data, luogo, cliente, orari e note.
- Sulla chiavetta diventa **una cartella con il suo nome**, la data per prima così stanno in ordine:
  `2027-06-14 Matrimonio Rossi`. Sulla stessa chiavetta convivono più eventi.

**Riconoscimento dai nomi delle cartelle**
- Quando catalogo una chiavetta che hai già, ogni cartella principale diventa un **evento proposto**: la data e il
  nome li legge dal nome della cartella (`2027-06-14 Rossi`, `14.06.27 Rossi`, `Rossi 14-06`…). Le cartelle senza
  data diventano liste (per esempio "House"). Le proposte le confermi tu, come in Review.
- I brani della chiavetta si riconoscono dal contenuto: ogni brano del catalogo mostra su quali chiavette e in quali
  eventi si trova.

**Preparare e aggiornare**
- *Metti sulla chiavetta*: scegli evento e chiavetta; SoundFinder dice se c'è spazio, crea la cartella dell'evento e
  copia i brani. Gli originali non si toccano mai.
- Quando la ricolleghi: "*DJ 2* collegata: 3 eventi; *Matrimonio Rossi*: 4 brani mancano, 9 in più". *Aggiorna*
  copia quelli che mancano; dalla chiavetta non cancella niente senza chiedere.
- Ogni chiavetta ricorda i suoi eventi passati.

**I tre modi di suonare**
- **CDJ:** i CDJ leggono il database che Rekordbox scrive sulla chiavetta, non le cartelle. SoundFinder esporta gli
  eventi in XML, Rekordbox li importa e scrive la chiavetta, con una playlist per evento; SoundFinder poi la
  riconosce e la cataloga.
- **Controller e lettori semplici:** cartelle per evento e una playlist M3U per ciascuna, scritte da SoundFinder.
- **Computer:** niente chiavetta; gli eventi vanno al software DJ in XML o M3U, con i brani dove sono.

**Deciso:** un brano che sta in due eventi della stessa chiavetta si copia in tutte e due le cartelle, perché nei
lettori si naviga per cartelle; SoundFinder dice quanto spazio costano le copie in più.

### Cinema: postproduzione

È SoundFinder com'è oggi.

- **C'è già:** categorie UCS e prefissi, ricerca in linguaggio naturale, Find Similar, forma d'onda e spettrogramma,
  modifiche non distruttive, loudness, mixdown e binaurale, Freesound, Open in Pro Tools o Resolve, Bridge, set di
  scorciatoie di Resolve, microfono, luogo e data dall'iXML.
- **Da fare:** **scena e take** dall'iXML/BWF, per l'audio dal set.

## Comune a tutte le stanze

Catalogo, barra di ricerca, player e master, tag, valutazioni, etichette, liste (esistono una volta sola; ogni stanza
mostra le sue), Log, Impostazioni.

## Condivisione con gli amici

Le stanze si condividono insieme alla libreria condivisa, così (deciso, 10/11/2026):
- le stanze sono le stesse quattro per tutti, quindi un amico vede i tuoi suoni condivisi nelle sue stanze secondo il
  tipo: i tuoi brani nel suo Club, i tuoi campioni nel suo Studio, i tuoi effetti nel suo Cinema;
- gli eventi sono liste, quindi si condividono uno per uno come le liste oggi;
- le chiavette restano tue: sono oggetti fisici, e il loro contenuto è già nei brani e negli eventi.

## Come si usano (deciso, 10/11/2026)

- La barra delle stanze in basso, come le pagine di Resolve. **Niente scorciatoie per ora** (⇧1…⇧4 sul Mac
  scriverebbero "!" nella ricerca).
- **Una stanza alla volta** per finestra, come Resolve.
- **La stanza principale dipende dal lavoro:** al primo avvio l'app chiede "Che lavoro fai?"; le stanze che non usi
  si nascondono dalla barra; l'app si riapre nell'ultima stanza usata.
- Niente stanze personalizzate in questa versione: le quattro sono fisse. Le differenze tra lavori diversi (per
  esempio matrimoni e club) si fanno con le liste.

## AI

- **Apple Intelligence** per tutto il testo: capire le ricerche, proporre tag, categorie, generi e strumenti dai nomi,
  creare una lista smart da una frase.
- **CLAP** (circa 150 MB, scaricato solo se lo attivi) per cercare dal suono e per simili migliori.
- Ogni stanza accende solo le analisi che le servono. Tutta l'app resta ben sotto i 10 GB.

## Decisioni del 10/11/2026 sulla fase 1

- I suoni senza tipo stanno in Import ▸ *Da classificare*; nelle stanze si vedono solo con *All*.
- Online (Freesound, siti, librerie degli amici) resta nella sidebar di tutte le stanze.
- La pagina Import ha a sinistra le sue pagine (Arrivati, Da classificare, Review, Bench, Library Health, File
  mancanti) e a destra il contenuto; Review e Library Health sono pagine, non più finestre.

## Fasi (una alla volta con build e test)

1. **Stanze e Import** (**fatta il 10/11/2026**): la barra, le stanze come filtri per tipo con *All*, brano o campione, la pagina Import con
   quello che c'è già, Cinema com'è oggi.
2. **Club:** collezione musicale, browser a colonne, Camelot, brani compatibili, chiavette ed eventi (riconoscimento,
   cartelle per evento, preparazione e aggiornamento), XML e M3U. **Fatto il 13/11/2026**: collezione (artista,
   album, genere, anno; colonne, ricerca, regole), browser, brani compatibili (±6 %, metà e doppio), M3U e XML per
   Rekordbox, copertina nel player. Camelot c'era già. **Restano** chiavette ed eventi, da provare con le tue
   chiavette.
3. **Studio:** strumento, loop / one-shot, pack, tonalità del progetto. **Fatta il 16/11/2026** (strumento dai nomi e,
   con l'analisi Full, dall'ascolto con il classificatore di Apple; browser Strumento → Loop o one-shot → Pack).
4. **Cinema e AI:** scena e take; Apple Intelligence; CLAP opzionale. **Fatta il 16/11/2026, tranne CLAP**: scena e take
   da iXML/BWF; Apple Intelligence per la ricerca in linguaggio naturale e per le liste smart da una frase.

La scrittura diretta dei database DJ sulle chiavette e il NAS (in sospeso) restano fuori.

## Domande aperte

1. **Primo esempio reale:** quali chiavette, eventi e generi, per provare sui tuoi dati (sempre su una copia)?