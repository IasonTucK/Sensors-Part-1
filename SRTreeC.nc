#include "SimpleRoutingTree.h"
#ifdef PRINTFDBG_MODE
	#include "printf.h"
#endif

// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Οι βιβλιοθήκες για μεγάλους αριθμούς (libgmp) και HMAC (libcrypto), με την ίδια σειρά όπως
// στο SRTreeC.nc του 5ου φροντιστηρίου. Χωρίς αυτά τα includes ο κώδικας του συνεργάτη (mpz_t, HMAC, ...) δεν έκανε
// compile. Για τη σύνδεση (link) χρειάζονται και τα flags -lgmp -lcrypto στο sim.extra (βλ. αναφορά).
#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <gmp.h>
#include <openssl/hmac.h>

// Αυτό είναι ο κώδικας που θα τρέχει ο κάθε αισθητήρας μόνος του.

// Ότι 'interface' προσθέσουμε εδώ, θα πρέπει αν το συνδέσουμε και στο 'SRTreeAppC.nc'

module SRTreeC
{
	// Εδώ αναφέρουμε όλα τα 'interfaces' που έχουμε
	// Να πετάξουμε όσα 'interfaces' δεν χρειάζονται (πχ. Leds)

	uses interface Boot;
	uses interface Leds;
	uses interface SplitControl as RadioControl;
	// ΑΦΑΙΡΕΣΗ: 'uses interface SplitControl as SerialControl;' (μέσα σε #ifdef SERIAL_EN).
	// Η σειριακή θύρα χρησιμοποιούνταν μόνο για να στέλνει η ρίζα τα NotifyParentMsg στο PC (πραγματικό hardware).

	uses interface Packet as RoutingPacket;
	uses interface AMSend as RoutingAMSend;
	uses interface AMPacket as RoutingAMPacket;

	// Νέα interfaces για τα δεδομένα συνάθροισης
	uses interface Packet as AggPacket;
	uses interface AMSend as AggAMSend;
	uses interface AMPacket as AggAMPacket;
	
	// ΑΦΑΙΡΕΣΗ: Τα interfaces NotifyAMSend, NotifyAMPacket, NotifyPacket.
	// Στο TAG δεν στέλνουμε NotifyParentMsg: ο πατέρας καταλαβαίνει τα παιδιά του όταν λάβει δεδομένα τους.

	// ΑΦΑΙΡΕΣΗ: Τα interfaces SerialAMSend, SerialAMPacket, SerialPacket (μέσα σε #ifdef SERIAL_EN).
	uses interface Timer<TMilli> as Led0Timer;
	uses interface Timer<TMilli> as Led1Timer;
	uses interface Timer<TMilli> as Led2Timer;
	uses interface Timer<TMilli> as RoutingMsgTimer;
	// ΠΡΟΣΘΗΚΗ: Ο περιοδικός μετρητής της εποχής. Χτυπάει μία φορά ανά εποχή, τη στιγμή που ο κόμβος
	// πρέπει να λειτουργήσει (ανάλογα με το βάθος του).
	uses interface Timer<TMilli> as EpochTimer;
	// ΠΡΟΣΘΗΚΗ: Μετρητής μιας χρήσης για την τυχαία καθυστέρηση της αποστολής προς τον πατέρα, μέσα στο slot του κόμβου.
	uses interface Timer<TMilli> as AggSendTimer;
	// ΠΡΟΣΘΗΚΗ: Μετρητής της αίτησης ένταξης στο δέντρο (JoinRequest), για κόμβους που έχασαν το routing μήνυμα.
	uses interface Timer<TMilli> as JoinTimer;
	// ΑΦΑΙΡΕΣΗ: 'uses interface Timer<TMilli> as LostTaskTimer;'
	// Η μόνη εντολή που τον ξεκινούσε ήταν σε σχόλιο, άρα δεν χτυπούσε ποτέ (νεκρός κώδικας).
	
	uses interface Receive as RoutingReceive;
	// ΠΡΟΣΘΗΚΗ: Λήψη των δεδομένων συνάθροισης από τα παιδιά. Ήταν ήδη συνδεδεμένο στο SRTreeAppC.nc
	// ('SRTreeC.AggReceive->...') αλλά δεν είχε δηλωθεί εδώ, οπότε δεν έκανε compile.
	uses interface Receive as AggReceive;
	// ΑΦΑΙΡΕΣΗ: 'uses interface Receive as NotifyReceive;' και 'uses interface Receive as SerialReceive;'
	
	uses interface PacketQueue as RoutingSendQueue;
	uses interface PacketQueue as RoutingReceiveQueue;
	
	// ΑΦΑΙΡΕΣΗ: Οι ουρές NotifySendQueue και NotifyReceiveQueue.

	// Νέες ουρές για τα δεδομένα συνάθροισης
	uses interface PacketQueue as AggSendQueue;
	uses interface PacketQueue as AggReceiveQueue;

	uses interface Random; // Για παραγωγή τυχαίων αριθμών
	// ΠΡΟΣΘΗΚΗ: Αρχικοποίηση (seed) της γεννήτριας τυχαίων αριθμών. Χωρίς αυτό το RandomC ξεκινάει πάντα
	// από seed = TOS_NODE_ID+1, άρα η ρίζα θα διάλεγε ΠΑΝΤΑ το ίδιο ερώτημα και την ίδια εποχή (όπως στο lab4).
	uses interface ParameterInit<uint16_t> as SeedInit;
}
implementation
{
	// [Μέρος 2] Μεταβλητές του SIES (κάθε κόμβος της προσομοίωσης έχει το δικό του αντίγραφο).
	mpz_t p_mpz;                 // Κοινός πρώτος αριθμός 32 bytes
	mpz_t childPsrSum;           // Συσσωρευτής PSR παιδιών (mod p)
	// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'uint8_t masterKey[20];' και 'uint8_t myKey[20];'. Τα κλειδιά K, k_i είναι πλέον
	// 32 bytes (όσο βγάζει το HMAC-SHA256), όπως στις διαφάνειες ("Όλα τα κλειδιά έχουν μέγεθος 32 bytes") και
	// στο test_sha.c του 5ου φροντιστηρίου ('char local_key[32]').
	uint8_t masterKey[SIES_KEY_BYTES]; // Κοινό Master Key K
	uint8_t myKey[SIES_KEY_BYTES];     // Ατομικό κλειδί k_i του κόμβου
	// [Μέρος 2] ΑΦΑΙΡΕΣΗ: 'uint8_t allKeys[MAX_NODES][20];'. Η ρίζα υπολογίζει το k_i ενός κόμβου μόνο όταν το
	// χρειαστεί (deriveNodeKey()), για όσους κόμβους βρει στο bitmap. Έτσι δεν χρειάζεται το NUM_NODES, που δεν
	// ήταν ορισμένο πουθενά, ούτε να ξέρει η ρίζα από πριν πόσοι κόμβοι θα συμμετέχουν.
	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Ποιοι κόμβοι συνεισφέρουν στο childPsrSum της τρέχουσας εποχής (bit i = κόμβος i).
	// Συνοδεύει πάντα το childPsrSum: ό,τι προστίθεται στο ένα, προστίθεται (OR) και στο άλλο.
	uint8_t childBitmap[SIES_BITMAP_BYTES];

	uint16_t  roundCounter; // Ορίζει σε ποιά εποχή είμαστε
	
	message_t radioRoutingSendPkt;
	// ΑΦΑΙΡΕΣΗ: 'message_t radioNotifySendPkt;' (NotifyParentMsg).
	// ΑΦΑΙΡΕΣΗ: 'message_t serialPkt;' και '//message_t serialRecPkt;' (σειριακή θύρα).
	
	// Αν είναι busy ο ασύρματος
	bool RoutingSendBusy=FALSE;
	// ΑΦΑΙΡΕΣΗ: 'bool NotifySendBusy=FALSE;' και 'bool serialBusy=FALSE;'
	
	// ΑΦΑΙΡΕΣΗ: Οι σημαίες lostRoutingSendTask, lostNotifySendTask, lostRoutingRecTask, lostNotifyRecTask.
	// Τις διάβαζε μόνο το LostTaskTimer.fired(), που δεν εκτελούνταν ποτέ.
	
	// Αρχικοποιούνατι σε τιμές που λένε 'δε ξέρω το βάθος μου' και 'δεν ξέρω τον πατέρα μου' και έπειτα τα αλλάξουν
	uint8_t curdepth; // Το τρέχον βάθος
	uint16_t parentID; // Ποιός είναι ο πατέρας μου

	// ΠΡΟΣΘΗΚΗ: Οι παράμετροι του ερωτήματος. Τις διαλέγει τυχαία η ρίζα και τις μαθαίνουν οι υπόλοιποι κόμβοι
	// από το RoutingMsg, κατά το χτίσιμο του δέντρου.
	// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν '1=SUM, 2=AVG, 3=VARIANCE, 4=MAX'. Το MAX δεν υπάρχει πια.
	uint8_t queryType; // 1=SECURE SUM, 2=SECURE AVG, 3=SECURE VARIANCE
	uint8_t epochSec; // Διάρκεια εποχής σε δευτερόλεπτα (30, 40, ..., 100)

	// ΠΡΟΣΘΗΚΗ: Η μέτρηση του κόμβου στην τρέχουσα εποχή.
	uint8_t measurement;

	// [Μέρος 2] ΑΦΑΙΡΕΣΗ: Οι ακρυπτογράφητοι συσσωρευτές του 1ου μέρους
	//     'uint16_t childSum;  uint32_t childSumSq;  uint8_t childCount;  uint8_t childMax;'
	// Τα παιδιά στέλνουν πλέον μόνο κρυπτογραφημένα PSR, που αθροίζονται στο childPsrSum (mod p) χωρίς να
	// αποκρυπτογραφηθούν (Φάση Συνένωσης M του SIES). Ο κόμβος δεν βλέπει ποτέ τις τιμές των παιδιών του.

	// ΠΡΟΣΘΗΚΗ: Αποστολή των δεδομένων συνάθροισης (ίδια λογική με τα routing μηνύματα: ουρά + task + busy).
	message_t radioAggSendPkt;
	bool AggSendBusy=FALSE;
	// TRUE από τη στιγμή που χτυπάει ο EpochTimer μέχρι να φύγει το μήνυμα προς τον πατέρα (στη διάρκεια της τυχαίας
	// καθυστέρησης). Τότε δεχόμαστε ακόμα δεδομένα από τα παιδιά για την τρέχουσα εποχή.
	bool aggPending=FALSE;
	// ΠΡΟΣΘΗΚΗ: Πόσες αιτήσεις ένταξης (JoinRequest) έχει στείλει ο κόμβος.
	uint8_t joinTries=0;

	
	// Αυτά είναι 'tasks' που ορίζω παρακάτω
	task void sendRoutingTask();
	task void receiveRoutingTask();
	task void sendAggTask(); // ΠΡΟΣΘΗΚΗ
	task void receiveAggTask(); // ΠΡΟΣΘΗΚΗ
	// ΑΦΑΙΡΕΣΗ: Οι δηλώσεις των tasks sendNotifyTask() και receiveNotifyTask().
	
	// ΑΦΑΙΡΕΣΗ: Οι συναρτήσεις setLostRoutingSendTask(), setLostNotifySendTask(), setLostNotifyRecTask(),
	// setLostRoutingRecTask(). Άλλαζαν μόνο τις σημαίες lost* του νεκρού μηχανισμού 'lost task'.

	// ΠΡΟΣΘΗΚΗ: Ξεκινάει (ή ξαναξεκινάει) τον περιοδικό μετρητή της εποχής, ανάλογα με το βάθος του κόμβου.
	// Χρονοπρογραμματισμός του TAG: ένας κόμβος σε βάθος d χτυπάει d slots ΠΡΙΝ το τέλος κάθε εποχής:
	//     1η φορά:   epochSec*1024 - curdepth*TIMER_SLOT_MILLI
	//     μετά:      κάθε epochSec*1024
	// Έτσι πρώτα λειτουργούν οι πιο βαθιοί κόμβοι, ένα slot μετά οι πατέρες τους κ.ο.κ., και τελευταία η ρίζα
	// (βάθος 0), ακριβώς στο τέλος της εποχής. Η ρίζα έχει το αποτέλεσμα ήδη στο τέλος της 1ης εποχής.
	// Το 'startPeriodicAt(t0, dt)' χτυπάει πρώτη φορά τη στιγμή t0+dt, οπότε δίνουμε t0 = -curdepth*TIMER_SLOT_MILLI
	// (αρνητικό: οι πράξεις γίνονται modulo 2^32, όπως στο σχόλιο 'startPeriodicAt(-45*1024,60*1024)' του lab4).
	// Ο χρόνος 0 είναι το boot του κόμβου (τοπικό ρολόι). Όλοι οι κόμβοι κάνουν boot σχεδόν ταυτόχρονα
	// (mySimulation.py: 10 sec + i ticks), οπότε τα τέλη των εποχών συμπίπτουν σε όλο το δίκτυο.
	void startEpochTimer()
	{
		uint32_t epochMilli = (uint32_t)epochSec * 1024;
		uint32_t offset = (uint32_t)curdepth * TIMER_SLOT_MILLI;

		call EpochTimer.startPeriodicAt((uint32_t)0 - offset, epochMilli);
		dbg("SRTreeC", "NodeID= %d : EpochTimer started, depth= %u , first fire at %u ms, period %u ms \n",
			TOS_NODE_ID, curdepth, epochMilli - offset, epochMilli);
	}

	// ΠΡΟΣΘΗΚΗ: Νέα μέτρηση σε κάθε εποχή. Στην 1η εποχή τυχαίος ακέραιος στο [1..100]. Στις επόμενες, τυχαίος
	// ακέραιος που απέχει το πολύ 25% από την προηγούμενη μέτρηση (low..high) και πάντα στο [1..100].
	void takeMeasurement()
	{
		uint8_t delta, low, high;

		if (roundCounter == 1)
		{
			measurement = (call Random.rand16() % 100) + 1;
		}
		else
		{
			delta = measurement / 4; // 25% της προηγούμενης μέτρησης (στρογγυλοποίηση προς τα κάτω)
			low = measurement - delta; // >= 1, αφού delta < measurement
			high = (measurement + delta > 100) ? 100 : measurement + delta;
			measurement = low + (call Random.rand16() % (high - low + 1));
		}
		dbg("Measurements", "epoch= %u node= %u depth= %u parent= %u measurement= %u \n",
			roundCounter, TOS_NODE_ID, curdepth, parentID, measurement);
	}

	// ΠΡΟΣΘΗΚΗ: Μηδενίζει το μερικό αποτέλεσμα των παιδιών, για να ξεκινήσει η επόμενη εποχή από την αρχή.
	// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'childSum = 0; childSumSq = 0; childCount = 0; childMax = 0;'.
	// Τώρα μηδενίζει το κρυπτογραφημένο άθροισμα των παιδιών και το bitmap των κόμβων που συμμετέχουν.
	// ΠΡΟΣΟΧΗ: Το childPsrSum πρέπει να έχει γίνει ήδη mpz_init (στο Boot.booted(), πριν την 1η κλήση).
	void resetChildData()
	{
		mpz_set_ui(childPsrSum, 0);
		memset(childBitmap, 0, SIES_BITMAP_BYTES);
	}

	// ======================================================================================================
	// ===== [Μέρος 2] SIES: ΚΡΥΠΤΟΓΡΑΦΙΚΕΣ ΣΥΝΑΡΤΗΣΕΙΣ (ΑΡΧΗ) ==============================================
	// Όλες οι συναρτήσεις αυτού του μπλοκ είναι απλή C (χωρίς 'call' και 'dbg'), ώστε να μπορούν να ελεγχθούν και
	// εκτός TinyOS με gcc (έτσι ελέγξαμε την αποκρυπτογράφηση για 64 κόμβους και τα 3 ερωτήματα).
	// Από τη libcrypto χρησιμοποιούνται ΜΟΝΟ οι συναρτήσεις του 5ου φροντιστηρίου: HMAC(), EVP_sha256(), EVP_sha1().
	// Όλοι οι μεγάλοι αριθμοί μετατρέπονται από/σε πίνακες bytes σε μορφή big-endian (byte 0 = το πιο σημαντικό),
	// όπως στον κώδικα του συνεργάτη (mpz_import/mpz_export με order=1, endian=1).
	// ======================================================================================================

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: "Κρυπτογραφεί" ένα string σε 32 bytes με HMAC-SHA256 (κλειδί = μήνυμα = το string).
	// Με αυτή παράγονται τα p, K, k_i από strings που ορίζουμε εμείς (όπως επιτρέπει η εκφώνηση).
	// Αντικαθιστά τις κλήσεις 'SHA256(...)' του Boot.booted() του συνεργάτη, γιατί η SHA256() δεν είναι από τις
	// συναρτήσεις του 5ου φροντιστηρίου (η εκφώνηση: "από τη libcrypto θα χρειαστείτε μόνο τις συναρτήσεις που
	// θα βρείτε στο 5ο φροντιστήριο") και θα χρειαζόταν επιπλέον το <openssl/sha.h>, που δεν γινόταν include.
	void hashString(const char* str, uint8_t out[SIES_KEY_BYTES])
	{
		unsigned int outLen = SIES_KEY_BYTES;
		HMAC(EVP_sha256(), str, strlen(str), (const uint8_t*)str, strlen(str), out, &outLen);
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Το μόνιμο κλειδί k_i του κόμβου με ID 'nodeId' (32 bytes). Το string περιέχει το ID, οπότε το
	// κλειδί είναι διαφορετικό για κάθε κόμβο. Το καλεί κάθε κόμβος για τον εαυτό του (Boot.booted()) και η ρίζα
	// για όσους κόμβους βρει στο bitmap μιας εποχής (siesEvaluate()).
	// Αντικαθιστά τον πίνακα 'allKeys[MAX_NODES][20]' του συνεργάτη, που η ρίζα γέμιζε για i = 0..NUM_NODES-1:
	// πλέον η ρίζα δεν χρειάζεται να ξέρει από πριν πόσοι κόμβοι υπάρχουν (το NUM_NODES δεν ήταν ορισμένο πουθενά).
	// Το memset είναι απαραίτητο: χωρίς αυτό τα bytes μετά το τέλος του string θα είχαν "σκουπίδια" της στοίβας
	// (το ίδιο πρόβλημα έχει το test_sha.c του φροντιστηρίου, που περνάει όλα τα 32 bytes του local_key στο HMAC).
	void deriveNodeKey(uint16_t nodeId, uint8_t out[SIES_KEY_BYTES])
	{
		char seedStr[32];
		memset(seedStr, 0, sizeof(seedStr));
		sprintf(seedStr, "SIES_NODE_KEY_%u", (unsigned int)nodeId);
		hashString(seedStr, out);
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Η εποχή t σε 2 bytes (big-endian), ακριβώς όπως τη φτιάχνει η computeMyPsr() του συνεργάτη.
	// Οι κόμβοι και η ρίζα ΠΡΕΠΕΙ να δίνουν στο HMAC την ίδια κωδικοποίηση της εποχής, αλλιώς βγαίνουν άλλα κλειδιά.
	void epochToBytes(uint16_t epoch, uint8_t buf[2])
	{
		buf[0] = (epoch >> 8) & 0xFF;
		buf[1] = epoch & 0xFF;
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: K_t = HMAC-SHA256(K, t). Κοινό κλειδί όλων των κόμβων για την εποχή t (32 bytes).
	void deriveKt(uint16_t epoch, uint8_t Kt[SIES_KEY_BYTES])
	{
		uint8_t epochBuf[2];
		unsigned int len = SIES_KEY_BYTES;
		epochToBytes(epoch, epochBuf);
		HMAC(EVP_sha256(), masterKey, SIES_KEY_BYTES, epochBuf, 2, Kt, &len);
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Τα κλειδιά της εποχής t ενός κόμβου με μόνιμο κλειδί 'key' (= k_i):
	//     k_{i,t}  = HMAC-SHA256(k_i, t)       (32 bytes)
	//     ss_{i,t} = HMAC-SHA1(k_{i,t}, t)     (20 bytes)
	// Το ss_{i,t} παράγεται από το ΚΛΕΙΔΙ ΤΗΣ ΕΠΟΧΗΣ k_{i,t}, όπως στη διαφάνεια "Φάση Αρχικοποίησης (I)" της διάλεξης
	// και στο test_sha.c του 5ου φροντιστηρίου (η δημοσίευση γράφει HM1(k_i, t)). Ο συνεργάτης το υπολόγιζε από το k_i.
	// Η ίδια συνάρτηση χρησιμοποιείται από τους κόμβους (computeMyPsr) και από τη ρίζα (siesEvaluate), ώστε να είναι
	// σίγουρα ίδια η παραγωγή των κλειδιών στις δύο πλευρές.
	void deriveEpochKeys(const uint8_t key[SIES_KEY_BYTES], uint16_t epoch,
	                     uint8_t kit[SIES_KEY_BYTES], uint8_t ss[SIES_SS_BYTES])
	{
		uint8_t epochBuf[2];
		unsigned int kitLen = SIES_KEY_BYTES;
		unsigned int ssLen = SIES_SS_BYTES;
		epochToBytes(epoch, epochBuf);
		HMAC(EVP_sha256(), key, SIES_KEY_BYTES, epochBuf, 2, kit, &kitLen);
		HMAC(EVP_sha1(),   kit, SIES_KEY_BYTES, epochBuf, 2, ss,  &ssLen);
	}

	// Βοηθητική: Μετατρέπει έναν μεγάλο αριθμό mpz_t σε πίνακα 32 bytes (πάντα 32 bytes, με μηδενικά μπροστά αν χρειάζεται)
	// [Μέρος 2] ΣΗΜΕΙΩΣΗ: Η συνάρτηση είναι του συνεργάτη και δεν άλλαξε. Υπήρχε όμως ΔΥΟ φορές στο αρχείο (και μετά το
	// Boot.booted()), που είναι λάθος μεταγλώττισης (redefinition). Το 2ο αντίγραφο αφαιρέθηκε.
	void mpzToBytes32(uint8_t out[32], const mpz_t val){
		size_t count = (mpz_sizeinbase(val, 2) + 7) / 8;
		memset(out, 0, 32);
		if (mpz_sgn(val) != 0 && count <= 32){
			mpz_export(out + (32 - count), NULL, 1, 1, 1, 0, val);
		}
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Το αντίστροφο της mpzToBytes32(): πίνακας 'len' bytes (big-endian) -> mpz_t.
	void bytesToMpz(mpz_t out, const uint8_t* buf, size_t len)
	{
		mpz_import(out, len, 1, 1, 1, 0, buf);
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Γράφει 'len' bytes σε δεκαεξαδική μορφή (για τις εκτυπώσεις της προσομοίωσης).
	// Το 'out' πρέπει να έχει χώρο τουλάχιστον 2*len+1 χαρακτήρων.
	void bytesToHex(const uint8_t* buf, uint8_t len, char* out)
	{
		uint8_t i;
		for (i = 0; i < len; i++)
		{
			sprintf(out + 2 * i, "%02x", buf[i]);
		}
		out[2 * len] = '\0';
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Βοηθητικές για το bitmap των κόμβων που συμμετέχουν (bit i του byte i/8 = κόμβος i).
	void bitmapSet(uint8_t bitmap[SIES_BITMAP_BYTES], uint16_t nodeId)
	{
		if (nodeId < MAX_NODES)
		{
			bitmap[nodeId / 8] |= (uint8_t)(1 << (nodeId % 8));
		}
	}

	bool bitmapTest(const uint8_t bitmap[SIES_BITMAP_BYTES], uint16_t nodeId)
	{
		return (bitmap[nodeId / 8] >> (nodeId % 8)) & 1;
	}

	// Βήμα 5 (Initialization Phase): Υπολογίζει το κρυπτογραφημένο PSR_i,t του κόμβου για την τρέχουσα εποχή
	// [Μέρος 2] ΣΗΜΕΙΩΣΗ: Η συνάρτηση είναι του συνεργάτη. Άλλαξε μόνο το βήμα 2 (παραγωγή κλειδιών), βλ. παρακάτω.
	// Το plaintext m_{i,t} (βήμα 3) και η κρυπτογράφηση (βήμα 4) έμειναν ίδια.
	void computeMyPsr(mpz_t outPsr){
		// [Μέρος 2] ΑΦΑΙΡΕΣΗ: 'uint8_t epochBuf[2];' (η εποχή μετατρέπεται πλέον μέσα στις deriveKt()/deriveEpochKeys()).
		uint8_t Kt_bytes[32];
		uint8_t kit_bytes[32];
		uint8_t ss_bytes[20];
		uint8_t m_buf[32];
		uint32_t v;
		uint32_t vSq;
		uint16_t cnt;
		mpz_t m_mpz, Kt_mpz, kit_mpz;

		// 1. [Μέρος 2] ΑΦΑΙΡΕΣΗ: Η μετατροπή της εποχής σε 2 bytes
		//        'epochBuf[0] = (roundCounter >> 8) & 0xFF;  epochBuf[1] = roundCounter & 0xFF;'
		//    γίνεται πλέον από την epochToBytes(), με ακριβώς την ίδια κωδικοποίηση.

		// 2. Παράγουμε τα 2 προσωρινά κλειδιά της εποχής (32B) και το secret share (20B)
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν
		//        HMAC(EVP_sha256(), masterKey, 20, epochBuf, 2, Kt_bytes, NULL);
		//        HMAC(EVP_sha256(), myKey,     20, epochBuf, 2, kit_bytes, NULL);
		//        HMAC(EVP_sha1(),   myKey,     20, epochBuf, 2, ss_bytes, NULL);
		//    Τώρα: (α) τα K, k_i είναι 32 bytes (όπως στις διαφάνειες: "Όλα τα κλειδιά έχουν μέγεθος 32 bytes"),
		//          (β) ss_{i,t} = HMAC-SHA1(k_{i,t}, t) αντί για HMAC-SHA1(k_i, t) (όπως διάλεξη + 5ο φροντιστήριο),
		//          (γ) γίνεται από τις ίδιες συναρτήσεις που χρησιμοποιεί και η ρίζα για την αποκρυπτογράφηση.
		deriveKt(roundCounter, Kt_bytes);
		deriveEpochKeys(myKey, roundCounter, kit_bytes, ss_bytes);

		// 3. Χτίζουμε τον καθαρό πίνακα m_buf (32 bytes) βάζοντας κάθε τιμή στο "κουτάκι" της
		memset(m_buf, 0, 32);
		v = (uint32_t)measurement;
		vSq = v * v;
		cnt = 1;

		if (queryType == 3){ // SECURE VARIANCE: χρειάζεται και το v^2 (bytes 0..3)
			m_buf[0] = (vSq >> 24) & 0xFF;
			m_buf[1] = (vSq >> 16) & 0xFF;
			m_buf[2] = (vSq >> 8)  & 0xFF;
			m_buf[3] = vSq & 0xFF;
		}

		// Σε όλα τα ερωτήματα (SUM, AVG, VARIANCE) βάζουμε τη μέτρηση v στα bytes 4..7
		m_buf[4] = (v >> 24) & 0xFF;
		m_buf[5] = (v >> 16) & 0xFF;
		m_buf[6] = (v >> 8)  & 0xFF;
		m_buf[7] = v & 0xFF;

		if (queryType == 2 || queryType == 3){ // AVG ή VARIANCE: χρειάζεται count=1 (bytes 8..9)
			m_buf[8] = (cnt >> 8) & 0xFF;
			m_buf[9] = cnt & 0xFF;
		}

		// Τα bytes 10..11 μένουν 0x00 (προστασία carry από άθροιση έως 64 secret shares)
		// Στα bytes 12..31 αντιγράφουμε το 20-byte secret share ss_{i,t}
		memcpy(&m_buf[12], ss_bytes, 20);

		// 4. Μετατρέπουμε τους πίνακες bytes σε μεγάλους αριθμούς mpz_t και κρυπτογραφούμε:
		//    outPsr = (Kt * m + kit) mod p
		mpz_inits(m_mpz, Kt_mpz, kit_mpz, NULL);
		mpz_import(m_mpz,   32, 1, 1, 1, 0, m_buf);
		mpz_import(Kt_mpz,  32, 1, 1, 1, 0, Kt_bytes);
		mpz_import(kit_mpz, 32, 1, 1, 1, 0, kit_bytes);

		mpz_mul(outPsr, Kt_mpz, m_mpz);
		mpz_add(outPsr, outPsr, kit_mpz);
		mpz_mod(outPsr, outPsr, p_mpz);

		// Αποδεσμεύουμε τη μνήμη των προσωρινών mpz_t
		mpz_clears(m_mpz, Kt_mpz, kit_mpz, NULL);
	}

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Φάση Αποτίμησης (E) του SIES: αποκρυπτογράφηση και επαλήθευση του τελικού PSR στη ρίζα.
	//   psrTotal: Το άθροισμα (mod p) όλων των PSR της εποχής (δικό της + όσα ήρθαν από τα παιδιά).
	//   bitmap:   Ποιοι κόμβοι συνεισφέρουν στο psrTotal.
	// Βήματα (δημοσίευση, ενότητα IV-A "Evaluation Phase", και διαφάνειες "Φάση Εκτίμησης (E)"):
	//   1. K_t = HMAC-SHA256(K, t) και K_t^{-1} mod p (mpz_invert).
	//   2. Για κάθε κόμβο i του bitmap: k_{i,t} και ss_{i,t}. Αθροίζονται σε Σk_{i,t} (mod p) και Σss_{i,t}.
	//   3. m_t = (PSR_t - Σk_{i,t}) * K_t^{-1} mod p  =  Σ m_{i,t}  (λόγω της ομομορφικής ιδιότητας).
	//   4. Έλεγχος ακεραιότητας/φρεσκάδας: τα bytes 10..31 του m_t (22 bytes = 20 bytes ss + 2 bytes για το κρατούμενο,
	//      αφού το άθροισμα έως 64 secret shares των 160 bits έχει έως 166 bits) πρέπει να είναι ΑΚΡΙΒΩΣ ίσα με Σss_{i,t}.
	//      Αν συγκρίναμε μόνο τα bytes 12..31 ο έλεγχος θα αποτύγχανε, γιατί το κρατούμενο πέφτει στα bytes 10..11.
	//   5. Εξαγωγή των πεδίων: bytes 0..3 = Σv^2, bytes 4..7 = Σv, bytes 8..9 = COUNT.
	//   6. Έλεγχος συνέπειας: τα πεδία που δεν χρησιμοποιεί το ερώτημα πρέπει να είναι 0, και το COUNT (AVG/VARIANCE)
	//      πρέπει να είναι ίσο με το πλήθος των κόμβων του bitmap.
	// Επιστρέφει SIES_OK ή κωδικό λάθους, και στους δείκτες τα αποκρυπτογραφημένα πεδία και το πλήθος των κόμβων.
	uint8_t siesEvaluate(mpz_t psrTotal, uint16_t epoch, const uint8_t bitmap[SIES_BITMAP_BYTES], uint8_t qType,
	                     uint32_t* sumSq, uint32_t* sum, uint16_t* count, uint8_t* nodes)
	{
		uint8_t Kt_bytes[SIES_KEY_BYTES];
		uint8_t key[SIES_KEY_BYTES];
		uint8_t kit_bytes[SIES_KEY_BYTES];
		uint8_t ss_bytes[SIES_SS_BYTES];
		uint8_t m_buf[32];
		uint16_t i;
		uint8_t status = SIES_OK;
		mpz_t Kt_mpz, KtInv, kSum, ssSum, tmp, m_mpz, sExtracted;

		mpz_inits(Kt_mpz, KtInv, kSum, ssSum, tmp, m_mpz, sExtracted, NULL);

		// 1. K_t και K_t^{-1} mod p (το K_t είναι 256 bits, άρα μπορεί να είναι > p: το ανάγουμε πρώτα mod p)
		deriveKt(epoch, Kt_bytes);
		bytesToMpz(Kt_mpz, Kt_bytes, SIES_KEY_BYTES);
		mpz_mod(Kt_mpz, Kt_mpz, p_mpz);
		if (mpz_invert(KtInv, Kt_mpz, p_mpz) == 0)
		{
			status = SIES_ERR_KEY; // K_t = 0 mod p (πρακτικά αδύνατο)
		}

		// 2. Σk_{i,t} και Σss_{i,t} ΜΟΝΟ για τους κόμβους που συμμετείχαν (bitmap)
		*nodes = 0;
		for (i = 0; i < MAX_NODES; i++)
		{
			if (bitmapTest(bitmap, i))
			{
				deriveNodeKey(i, key);
				deriveEpochKeys(key, epoch, kit_bytes, ss_bytes);
				bytesToMpz(tmp, kit_bytes, SIES_KEY_BYTES);
				mpz_add(kSum, kSum, tmp);
				bytesToMpz(tmp, ss_bytes, SIES_SS_BYTES);
				mpz_add(ssSum, ssSum, tmp);
				(*nodes)++;
			}
		}
		mpz_mod(kSum, kSum, p_mpz);

		// 3. m_t = (PSR_t - Σk_{i,t}) * K_t^{-1} mod p  (το mpz_mod δίνει πάντα μη αρνητικό αποτέλεσμα)
		mpz_sub(m_mpz, psrTotal, kSum);
		mpz_mod(m_mpz, m_mpz, p_mpz);
		mpz_mul(m_mpz, m_mpz, KtInv);
		mpz_mod(m_mpz, m_mpz, p_mpz);
		mpzToBytes32(m_buf, m_mpz);

		// 4. Έλεγχος ακεραιότητας: bytes 10..31 (22 bytes) == Σss_{i,t}
		bytesToMpz(sExtracted, &m_buf[10], 22);
		if ((status == SIES_OK) && (mpz_cmp(sExtracted, ssSum) != 0))
		{
			status = SIES_ERR_INTEGRITY;
		}

		// 5. Εξαγωγή των πεδίων του αθροίσματος
		*sumSq = ((uint32_t)m_buf[0] << 24) | ((uint32_t)m_buf[1] << 16) | ((uint32_t)m_buf[2] << 8) | m_buf[3];
		*sum   = ((uint32_t)m_buf[4] << 24) | ((uint32_t)m_buf[5] << 16) | ((uint32_t)m_buf[6] << 8) | m_buf[7];
		*count = ((uint16_t)m_buf[8] << 8) | m_buf[9];

		// 6. Έλεγχος συνέπειας των πεδίων με το ερώτημα και το bitmap
		if (status == SIES_OK)
		{
			if ((qType == 1) && ((*sumSq != 0) || (*count != 0)))       status = SIES_ERR_FIELDS;
			if ((qType == 2) && ((*sumSq != 0) || (*count != *nodes)))  status = SIES_ERR_FIELDS;
			if ((qType == 3) && (*count != *nodes))                     status = SIES_ERR_FIELDS;
		}

		mpz_clears(Kt_mpz, KtInv, kSum, ssSum, tmp, m_mpz, sExtracted, NULL);
		return status;
	}
	// ===== [Μέρος 2] SIES: ΚΡΥΠΤΟΓΡΑΦΙΚΕΣ ΣΥΝΑΡΤΗΣΕΙΣ (ΤΕΛΟΣ) ==============================================

	// [Μέρος 2] ΑΦΑΙΡΕΣΗ: Η συνάρτηση 'uint8_t aggMsgLength()', που επέστρεφε sizeof(SumAggMsg/AvgAggMsg/VarAggMsg/MaxAggMsg)
	// ανάλογα με το ερώτημα. Οι δομές αυτές δεν υπάρχουν πια (δεν έκανε compile) και όλα τα ερωτήματα στέλνουν πλέον
	// το ίδιο μήνυμα, οπότε παντού χρησιμοποιείται απευθείας το sizeof(SecureAggMsg).

	// [Μέρος 2] ΑΛΛΑΓΗ: Αντικαθιστά την 'void printResult()' του 1ου μέρους, που άθροιζε τις ΑΚΡΥΠΤΟΓΡΑΦΗΤΕΣ τιμές
	// childSum/childSumSq/childCount/childMax με τη μέτρηση της ρίζας (και αναφερόταν σε μεταβλητές που δεν υπάρχουν πια).
	// Η ρίζα τρέχει τελευταία στην εποχή (βάθος 0), όταν έχουν φτάσει τα PSR όλων των παιδιών της.
	void rootEvaluateEpoch()
	{
		mpz_t myPsr;
		uint32_t sumSq;
		uint32_t sum;
		uint16_t count;
		uint8_t nodes;
		uint8_t status;
		uint16_t i;
		uint16_t pos = 0;
		double mean;
		char list[MAX_NODES * 3 + 1]; // "63 " = 3 χαρακτήρες ανά κόμβο
		uint8_t psrBytes[32];
		char psrHex[65];

		// 1. Η ρίζα είναι και αυτή πηγή (διαφάνεια "Αρχιτεκτονική": "Ο χρήστης μπορεί να είναι κάποια από τις πηγές"),
		//    όπως και στο 1ο μέρος, όπου η μέτρηση της ρίζας μετρούσε στο αποτέλεσμα: προσθέτει το δικό της PSR.
		mpz_init(myPsr);
		computeMyPsr(myPsr);
		mpz_add(childPsrSum, childPsrSum, myPsr);
		mpz_mod(childPsrSum, childPsrSum, p_mpz);
		mpz_clear(myPsr);
		bitmapSet(childBitmap, TOS_NODE_ID);

		mpzToBytes32(psrBytes, childPsrSum);
		bytesToHex(psrBytes, 32, psrHex);
		dbg("Results", "EPOCH %u : final PSR_t = %s \n", roundCounter, psrHex);

		// 2. Αποκρυπτογράφηση και επαλήθευση
		status = siesEvaluate(childPsrSum, roundCounter, childBitmap, queryType, &sumSq, &sum, &count, &nodes);

		// Λίστα με τα IDs των κόμβων που συμμετείχαν (από το bitmap)
		list[0] = '\0';
		for (i = 0; i < MAX_NODES; i++)
		{
			if (bitmapTest(childBitmap, i))
			{
				pos += sprintf(list + pos, "%u ", (unsigned int)i);
			}
		}
		dbg("Results", "EPOCH %u : decrypted fields: sumSq= %lu , sum= %lu , count= %u | participants (%u): %s\n",
			roundCounter, (unsigned long)sumSq, (unsigned long)sum, count, nodes, list);

		// 3. Τυπώνουμε το αποτέλεσμα ΜΟΝΟ αν πέρασε τον έλεγχο. Αλλιώς τυπώνουμε ότι απορρίφθηκε, ώστε να μη "χαθεί"
		//    (= περάσει χωρίς εκτύπωση) καμία εποχή, όπως ζητάει η εκφώνηση.
		if (status != SIES_OK)
		{
			dbg("Results", "EPOCH %u : *** INTEGRITY CHECK FAILED (code %u) - result REJECTED *** \n", roundCounter, status);
			return;
		}

		switch (queryType)
		{
			case 1:
				dbg("Results", "EPOCH %u : SECURE SUM = %lu  [integrity OK] \n", roundCounter, (unsigned long)sum);
				break;
			case 2:
				dbg("Results", "EPOCH %u : SECURE AVG = %.2f (sum= %lu , count= %u)  [integrity OK] \n",
					roundCounter, (double)sum / count, (unsigned long)sum, count);
				break;
			case 3:
				// VAR = E[v^2] - (E[v])^2 = sumSq/count - (sum/count)^2
				mean = (double)sum / count;
				dbg("Results", "EPOCH %u : SECURE VARIANCE = %.2f (sum= %lu , sumSq= %lu , count= %u)  [integrity OK] \n",
					roundCounter, (double)sumSq / count - mean * mean, (unsigned long)sum, (unsigned long)sumSq, count);
				break;
		}
	}

	void setRoutingSendBusy(bool state)
	{
		atomic{
		RoutingSendBusy=state;
		}
		if(state==TRUE)
		{
			call Leds.led0On();
			call Led0Timer.startOneShot(TIMER_LEDS_MILLI);
		}
		else 
		{
			//call Leds.led0Off();
		}
	}
	
	// [Μέρος 2] Φάση Setup του SIES: κάθε κόμβος παράγει μόνος του τα p, K, k_i (χωρίς ανταλλαγή μηνυμάτων).
	event void Boot.booted(){
		uint8_t pHash[32];
		char pHex[65];
		// [Μέρος 2] ΑΦΑΙΡΕΣΗ: 'uint8_t tmpHash[32];', 'char seedStr[32];' και 'uint8_t i;'. Χρειάζονταν μόνο για τις
		// κλήσεις SHA256() και τον βρόχο του allKeys, που αντικαταστάθηκαν (βλ. παρακάτω).

		// 1. Παραγωγή κοινού πρώτου αριθμού p (ίδιος σε όλους)
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'SHA256((const uint8_t*)"SIES_COMMON_PRIME_P", 19, pHash);'
		// Χρησιμοποιούμε HMAC-SHA256 (hashString()), γιατί η SHA256() δεν είναι από τις συναρτήσεις του 5ου φροντιστηρίου.
		// Τα υπόλοιπα βήματα του συνεργάτη έμειναν ίδια: το πιο σημαντικό byte γίνεται 01xxxxxx, άρα ο αριθμός είναι στο
		// [2^254, 2^255), και η mpz_nextprime() δίνει τον επόμενο πρώτο. Το p είναι μεγαλύτερο από κάθε δυνατό άθροισμα
		// plaintexts (< 2^244), οπότε το mod p δεν "αναδιπλώνει" ποτέ το άθροισμα των m_{i,t}.
		hashString("SIES_COMMON_PRIME_P", pHash);
		pHash[0] = (pHash[0] & 0x7F) | 0x40;
		mpz_init(p_mpz);
		mpz_import(p_mpz, 32, 1, 1, 1, 0, pHash);
		mpz_nextprime(p_mpz, p_mpz);

		// Αρχικοποίηση του συσσωρευτή παιδιών σε 0
		mpz_init_set_ui(childPsrSum, 0);

		// 2. Παραγωγή Master Key K (ίδιο σε όλους)
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'SHA256((const uint8_t*)"SIES_MASTER_KEY_K", 17, tmpHash); memcpy(masterKey, tmpHash, 20);'
		// Τώρα HMAC-SHA256 και κρατάμε και τα 32 bytes.
		hashString("SIES_MASTER_KEY_K", masterKey);

		// 3. Παραγωγή προσωπικού κλειδιού k_i (διαφορετικό ανά κόμβο λόγω TOS_NODE_ID)
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'sprintf(seedStr, "SIES_NODE_KEY_%u", TOS_NODE_ID); SHA256(...); memcpy(myKey, tmpHash, 20);'
		// Τώρα με την deriveNodeKey(), την ΙΔΙΑ συνάρτηση που χρησιμοποιεί η ρίζα για να βρει το k_i κάθε κόμβου.
		deriveNodeKey(TOS_NODE_ID, myKey);

		// 4. [Μέρος 2] ΑΦΑΙΡΕΣΗ: Ο βρόχος της ρίζας
		//        'if (TOS_NODE_ID == 0) { for (i = 0; i < NUM_NODES; i++) { ... memcpy(allKeys[i], tmpHash, 20); } }'
		//    Η ρίζα βρίσκει το k_i ενός κόμβου μόνο όταν το χρειαστεί, με την deriveNodeKey(i, ...) (βλ. siesEvaluate()).

		// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Εκτύπωση του p (μία φορά, από τη ρίζα), για τα παραδείγματα εκτέλεσης της αναφοράς.
		if (TOS_NODE_ID == 0)
		{
			mpzToBytes32(pHash, p_mpz);
			bytesToHex(pHash, 32, pHex);
			dbg("SRTreeC", "SIES setup: p = %s \n", pHex);
		}

		// Ο παλιός κώδικας
		call RadioControl.start();
		setRoutingSendBusy(FALSE);
		roundCounter = 0;
		resetChildData(); // [Μέρος 2] Μηδενίζει πλέον και το childBitmap (το childPsrSum έχει ήδη γίνει init παραπάνω)
		call SeedInit.init(sim_time() % 1024);

		if (TOS_NODE_ID == 0)
		{
			curdepth = 0;
			parentID = 0;
		}
		else
		{
			curdepth = -1;
			parentID = -1;
		}
	}

	// [Μέρος 2] ΑΦΑΙΡΕΣΗ: Εδώ υπήρχε 2ο αντίγραφο της 'void mpzToBytes32(uint8_t out[32], const mpz_t val)'.
	// Δύο ορισμοί της ίδιας συνάρτησης δεν κάνουν compile (redefinition). Κρατήθηκε μόνο ο ορισμός πιο πάνω.

	event void RadioControl.startDone(error_t err) // To 'boot' του αισθητήρα ολοκληρώθηκε (ήρθε το event)
	{
		if (err == SUCCESS)
		{
			dbg("Radio" , "Radio initialized successfully!!!\n");
#ifdef PRINTFDBG_MODE
			printf("Radio initialized successfully!!!\n");
			printfflush();
#endif
			
			//call RoutingMsgTimer.startOneShot(TIMER_PERIOD_MILLI);
			//call RoutingMsgTimer.startPeriodic(TIMER_PERIOD_MILLI);
			//call LostTaskTimer.startPeriodic(SEND_CHECK_MILLIS);

			// Αν είσαι ο κόμβος 0, περίμενε λίγη ώρα να κάνουν 'boot' και οι υπόλοιποι αισθητήρες
			if (TOS_NODE_ID==0)
			{
				// ΠΡΟΣΘΗΚΗ: Η ρίζα διαλέγει τυχαία το ερώτημα και τη διάρκεια της εποχής, ΠΡΙΝ στείλει το
				// πρώτο routing μήνυμα, ώστε να διαδοθούν μέσα σε αυτό σε όλο το δίκτυο (χωρίς επιπλέον μηνύματα).
				queryType = (call Random.rand16() % 3) + 1; // 1=SECURE SUM, 2=SECURE AVG, 3=SECURE VARIANCE
				epochSec = ((call Random.rand16() % 8) + 3) * 10; // 3..10 επί 10 -> 30, 40, ..., 100 sec
				// [Μέρος 2] ΑΛΛΑΓΗ: Στην εκτύπωση ήταν "(1=SUM, 2=AVG, 3=VARIANCE, 4=MAX)".
				dbg("SRTreeC", "ROOT: queryType= %u (1=SECURE SUM, 2=SECURE AVG, 3=SECURE VARIANCE) , epochSec= %u \n", queryType, epochSec);

				// ΠΡΟΣΘΗΚΗ: Η ρίζα (βάθος 0) ξεκινάει τον μετρητή της εποχής: χτυπάει στο τέλος κάθε εποχής.
				startEpochTimer();

				call RoutingMsgTimer.startOneShot(TIMER_FAST_PERIOD);
			}
			else
			{
				// ΠΡΟΣΘΗΚΗ: Κάθε άλλος κόμβος ελέγχει μετά από JOIN_WAIT_MILLI (+ τυχαία καθυστέρηση, για να μη στέλνουν
				// όλοι μαζί) αν μπήκε στο δέντρο. Αν όχι, στέλνει αίτηση ένταξης (βλ. JoinTimer.fired()).
				call JoinTimer.startOneShot(JOIN_WAIT_MILLI + (call Random.rand16() % TIMER_FAST_PERIOD));
			}
		}
		else
		{
			dbg("Radio" , "Radio initialization failed! Retrying...\n");
#ifdef PRINTFDBG_MODE
			printf("Radio initialization failed! Retrying...\n");
			printfflush();
#endif
			call RadioControl.start();
		}
	}
	
	event void RadioControl.stopDone(error_t err)
	{ 
		dbg("Radio", "Radio stopped!\n");
#ifdef PRINTFDBG_MODE
		printf("Radio stopped!\n");
		printfflush();
#endif
	}
	// ΑΦΑΙΡΕΣΗ: Τα events SerialControl.startDone() και SerialControl.stopDone() (σειριακή θύρα).
	
	// ΑΦΑΙΡΕΣΗ: Το event LostTaskTimer.fired(). Ξαναέκανε post τα tasks που είχαν 'χαθεί', αλλά ο LostTaskTimer
	// δεν ξεκινούσε ποτέ. Δεν χρειάζεται αντικατάσταση: αν η sendRoutingTask() βρει τον ασύρματο busy, το
	// RoutingAMSend.sendDone() την ξανακάνει post μόλις τελειώσει η τρέχουσα αποστολή (αφού η ουρά δεν είναι άδεια).
	
	// ΠΡΟΣΘΗΚΗ: Αίτηση ένταξης στο δέντρο (JoinRequest).
	// Το δέντρο χτίζεται μία φορά και κάθε κόμβος στέλνει το routing μήνυμά του μία φορά. Αν ένας κόμβος δεν ακούσει κανένα
	// routing μήνυμα (θόρυβος ή σύγκρουση), δεν μπαίνει ποτέ στο δέντρο και λείπει από όλες τις εποχές. Γι' αυτό, αν μετά
	// από JOIN_WAIT_MILLI δεν έχει πατέρα, στέλνει broadcast ένα routing μήνυμα ΧΩΡΙΣ δεδομένα (0 bytes). Όποιος γείτονας
	// είναι ήδη στο δέντρο το λαμβάνει και ξαναστέλνει το routing μήνυμά του (βλ. receiveRoutingTask()), οπότε ο κόμβος
	// μπαίνει στο δέντρο με τον κανονικό τρόπο. Επιπλέον μηνύματα στέλνονται μόνο όταν κάποιος κόμβος έχασε το routing.
	event void JoinTimer.fired()
	{
		message_t tmp;

		if ((parentID < 65535) || (joinTries >= JOIN_MAX_TRIES))
		{
			return; // Μπήκε ήδη στο δέντρο ή έστειλε όσες αιτήσεις επιτρέπονται
		}
		if (call RoutingSendQueue.full())
		{
			return;
		}

		call RoutingAMPacket.setDestination(&tmp, AM_BROADCAST_ADDR);
		call RoutingPacket.setPayloadLength(&tmp, 0); // Κενό μήνυμα: το μέγεθος 0 το ξεχωρίζει από το RoutingMsg
		if (call RoutingSendQueue.enqueue(tmp) == SUCCESS)
		{
			joinTries++;
			dbg("SRTreeC", "NodeID= %d : no parent, JoinRequest %u sent \n", TOS_NODE_ID, joinTries);
			if (call RoutingSendQueue.size() == 1)
			{
				post sendRoutingTask();
			}
		}

		// Αν δεν απαντήσει κανείς, ξαναδοκιμάζουμε (το πολύ JOIN_MAX_TRIES φορές συνολικά).
		call JoinTimer.startOneShot(JOIN_WAIT_MILLI + (call Random.rand16() % TIMER_FAST_PERIOD));
	}

	event void RoutingMsgTimer.fired()
	{
		message_t tmp;
		error_t enqueueDone;
		
		RoutingMsg* mrpkt;
		dbg("SRTreeC", "RoutingMsgTimer fired!  radioBusy = %s \n",(RoutingSendBusy)?"True":"False");
#ifdef PRINTFDBG_MODE
		printfflush();
		printf("RoutingMsgTimer fired!  radioBusy = %s \n",(RoutingSendBusy)?"True":"False");
		printfflush();
#endif

		// ΑΦΑΙΡΕΣΗ (TODO: 'Στο tag, το routing στέλνεται ΜΟΝΟ μια φορά'): Εδώ υπήρχε το μπλοκ
		//   if (TOS_NODE_ID==0) { roundCounter+=1; <εκτύπωση ROUND>; call RoutingMsgTimer.startOneShot(TIMER_PERIOD_MILLI); }
		// με το οποίο η ρίζα ξαναέστελνε routing μήνυμα (δηλαδή ξαναέχτιζε το δέντρο) κάθε TIMER_PERIOD_MILLI (~150 sec).
		// Στο TAG η τοπολογία είναι στατική, οπότε το δέντρο χτίζεται ΜΙΑ φορά, στην αρχή.
		// (Επιπλέον, το TIMER_PERIOD_MILLI δεν υπάρχει πια στο SimpleRoutingTree.h, οπότε δεν έκανε compile.)
		
		if(call RoutingSendQueue.full())
		// Εδώ θα πρέπει να στειλώ τα routing μηνύματα
		{
#ifdef PRINTFDBG_MODE
			printf("RoutingSendQueue is FULL!!! \n");
			printfflush();
#endif
			return;
		}
		
		
		mrpkt = (RoutingMsg*) (call RoutingPacket.getPayload(&tmp, sizeof(RoutingMsg)));
		if(mrpkt==NULL)
		{
			dbg("SRTreeC","RoutingMsgTimer.fired(): No valid payload... \n");
#ifdef PRINTFDBG_MODE
			printf("RoutingMsgTimer.fired(): No valid payload... \n");
			printfflush();
#endif
			return;
		}
		// Εδώ γεμίζουμε τα περιεχόμενα του μηνύματος
		atomic{
		// ΑΦΑΙΡΕΣΗ (TODO: 'Το να λέω μέσα στο μήνυμα το ποιός είμαι εγώ που το στέλνω είναι άσκοπο, αφού από το
		// interface AMPacket, είπαμε ότι αυτό αναφέρεται στην κεφαλή του πακέτου'): 'mrpkt->senderID=TOS_NODE_ID;'
		// Το ActiveMessage βάζει αυτόματα τη διεύθυνση του αποστολέα στην κεφαλή κάθε πακέτου, οπότε ο παραλήπτης
		// τη βρίσκει με 'call RoutingAMPacket.source(msg)'. Γλιτώνουμε 2 bytes σε κάθε routing μήνυμα.
		mrpkt->depth = curdepth; // Το βάθος του τρέχοντος κόμβου
		// ΠΡΟΣΘΗΚΗ: Μαζί με το βάθος στέλνουμε και τις παραμέτρους του ερωτήματος, ώστε να τις μάθουν οι γείτονες.
		mrpkt->queryType = queryType;
		mrpkt->epochSec = epochSec;
		}
		dbg("SRTreeC" , "Sending RoutingMsg... \n");

#ifdef PRINTFDBG_MODE
		printf("NodeID= %d : RoutingMsg sending...!!!! \n", TOS_NODE_ID);
		printfflush();
#endif		

		// Στην κεφαλή του μηνύματος βάζουμε και τον αποδέκτη (που εδώ είναι broadcast) και το μέγεθος του μηνύματος
		call RoutingAMPacket.setDestination(&tmp, AM_BROADCAST_ADDR);
		call RoutingPacket.setPayloadLength(&tmp, sizeof(RoutingMsg));
		
		enqueueDone=call RoutingSendQueue.enqueue(tmp); // Το βάζουμε στην ουρά των μηνυμάτων

		if( enqueueDone==SUCCESS) // Αν η ουρά δεν είναι γεμάτη
		{
			// Αν είναι το 1ο μήνυμα στην ουρά, κάνε 'sendRoutingTask'
			// NOTE: Αυτό το κάνουμε μόνο στο 1ο, διότι αν είχαμε 2, το 1ο θα έκανε το 'sendRoutingTask' και θα έστελνε και το 2ο αυτόματα.
			if (call RoutingSendQueue.size()==1)
			{
				dbg("SRTreeC", "SendTask() posted!!\n");
#ifdef PRINTFDBG_MODE
				printf("SendTask() posted!!\n");
				printfflush();
#endif
				post sendRoutingTask();
			}
			
			dbg("SRTreeC","RoutingMsg enqueued successfully in SendingQueue!!!\n");
#ifdef PRINTFDBG_MODE
			printf("RoutingMsg enqueued successfully in SendingQueue!!!\n");
			printfflush();
#endif
		}
		else
		{
			dbg("SRTreeC","RoutingMsg failed to be enqueued in SendingQueue!!!");
#ifdef PRINTFDBG_MODE			
			printf("RoutingMsg failed to be enqueued in SendingQueue!!!\n");
			printfflush();
#endif
		}		
	}
	
	// ΠΡΟΣΘΗΚΗ: Χτυπάει μία φορά σε κάθε εποχή, στο slot του κόμβου (βλ. startEpochTimer()).
	// Μέχρι αυτή τη στιγμή τα παιδιά (ένα slot νωρίτερα) έχουν ήδη στείλει τα δεδομένα τους.
	event void EpochTimer.fired()
	{
		roundCounter += 1;

		if (TOS_NODE_ID==0)
		{
			dbg("SRTreeC", "\n ##################################### \n");
			dbg("SRTreeC", "#######   EPOCH   %u    ############## \n", roundCounter);
			dbg("SRTreeC", "#####################################\n");
		}
		// ΑΛΛΑΓΗ: Αφαιρέθηκε το sim_time_string() από την εκτύπωση (το dbg τυπώνει ήδη τον χρόνο).
		dbg("SRTreeC", "NodeID= %d : EpochTimer fired, epoch= %u , depth= %u \n", TOS_NODE_ID, roundCounter, curdepth);

		// ΠΡΟΣΘΗΚΗ: Νέα μέτρηση της εποχής.
		takeMeasurement();

		if (TOS_NODE_ID==0)
		{
			// ΠΡΟΣΘΗΚΗ: Η ρίζα είναι η τελευταία που λειτουργεί στην εποχή (ακριβώς στο τέλος της):
			// τυπώνει το τελικό αποτέλεσμα και ξεκινάει την επόμενη εποχή από την αρχή.
			// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'printResult();'. Η ρίζα προσθέτει το δικό της PSR, αποκρυπτογραφεί, ελέγχει την
			// ακεραιότητα και τυπώνει το αποτέλεσμα (Φάση Αποτίμησης E, βλ. rootEvaluateEpoch()).
			rootEvaluateEpoch();
			resetChildData();
		}
		else
		{
			// ΠΡΟΣΘΗΚΗ: Κάθε άλλος κόμβος στέλνει στον πατέρα του μετά από τυχαία καθυστέρηση στο [0, TIMER_SLOT_MILLI/2).
			// Έτσι τα αδέρφια (ίδιο βάθος, ίδιο slot) δεν στέλνουν ταυτόχρονα (λιγότερες συγκρούσεις), και το μήνυμα φτάνει
			// τουλάχιστον μισό slot πριν λειτουργήσει ο πατέρας.
			aggPending = TRUE;
			call AggSendTimer.startOneShot(call Random.rand16() % (TIMER_SLOT_MILLI / 2));
		}
	}

	// ΠΡΟΣΘΗΚΗ: Φτιάχνει το μερικό αποτέλεσμα του υποδέντρου (δική μας μέτρηση + δεδομένα παιδιών) στη δομή
	// του ερωτήματος και το βάζει στην ουρά αποστολής προς τον πατέρα (unicast).
	// [Μέρος 2] ΑΛΛΑΓΗ: Ολόκληρο το σώμα. Πριν, ανάλογα με το queryType, γέμιζε ένα SumAggMsg / AvgAggMsg / VarAggMsg /
	// MaxAggMsg με childSum + measurement κ.λπ. (ακρυπτογράφητα). Τώρα, για ΟΛΑ τα ερωτήματα:
	//   1. Φάση Αρχικοποίησης (I): ο κόμβος κρυπτογραφεί τη μέτρησή του, PSR_{i,t} = computeMyPsr() (κώδικας συνεργάτη).
	//   2. Φάση Συνένωσης (M):     PSR' = (PSR_{i,t} + childPsrSum) mod p, όπου childPsrSum = Σ PSR των παιδιών (mod p).
	//                              Ο κόμβος ΔΕΝ αποκρυπτογραφεί τίποτα (δεν έχει τα κλειδιά των παιδιών του).
	//   3. Στέλνει στον πατέρα SecureAggMsg = { εποχή t, bitmap (παιδιά + ο ίδιος), PSR' σε 32 bytes }.
	event void AggSendTimer.fired()
	{
		message_t tmp;
		SecureAggMsg* smsg;
		mpz_t myPsr;
		uint8_t psrBytes[32];
		char psrHex[65];
		uint8_t i;
		// [Μέρος 2] ΑΦΑΙΡΕΣΗ: 'SumAggMsg* sumMsg; AvgAggMsg* avgMsg; VarAggMsg* varMsg; MaxAggMsg* maxMsg;'
		// και 'uint8_t len = aggMsgLength();' (το μέγεθος είναι πλέον πάντα sizeof(SecureAggMsg)).

		aggPending = FALSE;

		// [Μέρος 2] ΑΦΑΙΡΕΣΗ: Ο έλεγχος 'if (len == 0) { ... unknown queryType ... }' (δεν υπάρχει πια aggMsgLength()).
		if (call AggSendQueue.full())
		{
			dbg("SRTreeC", "AggSendQueue is FULL!!! \n");
			resetChildData();
			return;
		}

		smsg = (SecureAggMsg*) (call AggPacket.getPayload(&tmp, sizeof(SecureAggMsg)));
		if (smsg == NULL)
		{
			// Αν το TOSH_DATA_LENGTH στο Makefile είναι < 41, το getPayload επιστρέφει NULL.
			dbg("SRTreeC", "AggSendTimer.fired(): No valid payload (check TOSH_DATA_LENGTH >= %u)! \n", (unsigned int)sizeof(SecureAggMsg));
			resetChildData();
			return;
		}

		// 1. Φάση Αρχικοποίησης (I): PSR_{i,t} = (K_t * m_{i,t} + k_{i,t}) mod p
		mpz_init(myPsr);
		computeMyPsr(myPsr);

		// 2. Φάση Συνένωσης (M): πρόσθεση με τα PSR των παιδιών (mod p) και προσθήκη του εαυτού μας στο bitmap
		mpz_add(childPsrSum, childPsrSum, myPsr);
		mpz_mod(childPsrSum, childPsrSum, p_mpz);
		mpz_clear(myPsr);
		bitmapSet(childBitmap, TOS_NODE_ID);

#ifdef SIES_ATTACK_DEMO
		// [Μέρος 2] ΠΡΟΣΘΗΚΗ (μόνο για επίδειξη, ΔΕΝ μεταγλωττίζεται κανονικά): Αν το Makefile έχει
		// 'CFLAGS += -DSIES_ATTACK_DEMO', ο κόμβος 1 "αλλοιώνει" το PSR που προωθεί στην εποχή 3 (προσθέτει 1).
		// Έτσι φαίνεται στην αναφορά ότι η ρίζα εντοπίζει την αλλοίωση (INTEGRITY CHECK FAILED).
		if ((TOS_NODE_ID == 1) && (roundCounter == 3))
		{
			mpz_add_ui(childPsrSum, childPsrSum, 1);
			mpz_mod(childPsrSum, childPsrSum, p_mpz);
			dbg("SRTreeC", "ATTACK DEMO: node %u tampered with the PSR of epoch %u \n", TOS_NODE_ID, roundCounter);
		}
#endif

		// 3. Γέμισμα του μηνύματος (το nx_uint8_t γράφεται byte-byte, οπότε δεν υπάρχει θέμα endianness)
		mpzToBytes32(psrBytes, childPsrSum);
		smsg->epoch = (uint8_t)roundCounter;
		for (i = 0; i < SIES_BITMAP_BYTES; i++)
		{
			smsg->bitmap[i] = childBitmap[i];
		}
		for (i = 0; i < SIES_KEY_BYTES; i++)
		{
			smsg->psr[i] = psrBytes[i];
		}

		bytesToHex(psrBytes, 32, psrHex);
		dbg("Messages", "epoch= %u node= %u to= %u PSR= %s \n", roundCounter, TOS_NODE_ID, parentID, psrHex);

		// Το μήνυμα πάει ΜΟΝΟ στον πατέρα. Έτσι ο πατέρας αναγνωρίζει τα παιδιά του (βλ. TODO για το NotifyParentMsg).
		call AggAMPacket.setDestination(&tmp, parentID);
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'setPayloadLength(&tmp, len);'
		call AggPacket.setPayloadLength(&tmp, sizeof(SecureAggMsg));

		// Τα δεδομένα των παιδιών αυτής της εποχής μπήκαν στο μήνυμα: μηδενίζουμε για την επόμενη εποχή.
		// [Μέρος 2] Το resetChildData() μηδενίζει πλέον το childPsrSum και το childBitmap.
		resetChildData();

		if (call AggSendQueue.enqueue(tmp) == SUCCESS)
		{
			if (call AggSendQueue.size() == 1)
			{
				post sendAggTask();
			}
		}
		else
		{
			dbg("SRTreeC", "AggMsg failed to be enqueued in AggSendQueue!!! \n");
		}
	}

	event void Led0Timer.fired()
	{
		call Leds.led0Off();
	}
	event void Led1Timer.fired()
	{
		call Leds.led1Off();
	}
	event void Led2Timer.fired()
	{
		call Leds.led2Off();
	}

	// Εδώ είναι το event για όταν στέλνουμε ένα μήνυμα
	event void RoutingAMSend.sendDone(message_t * msg , error_t err)
	{
		dbg("SRTreeC", "A Routing package sent... %s \n",(err==SUCCESS)?"True":"False");
#ifdef PRINTFDBG_MODE
		printf("A Routing package sent... %s \n",(err==SUCCESS)?"True":"False");
		printfflush();
#endif
		
		dbg("SRTreeC" , "Package sent %s \n", (err==SUCCESS)?"True":"False");
#ifdef PRINTFDBG_MODE
		printf("Package sent %s \n", (err==SUCCESS)?"True":"False");
		printfflush();
#endif
		setRoutingSendBusy(FALSE);
		
		// Αν η ουρά μηνυμάτων δεν είναι άδεια, στείλε και το επόμενο μήνυμα
		if(!(call RoutingSendQueue.empty()))
		{
			post sendRoutingTask();
		}
		//call Leds.led0Off();
	
		
	}
	
	// ΑΦΑΙΡΕΣΗ: Τα events NotifyAMSend.sendDone() (NotifyParentMsg) και SerialAMSend.sendDone() (σειριακή θύρα).
	
	// ΠΡΟΣΘΗΚΗ: Event για το AggAMSend (το nesC απαιτεί να υλοποιούνται όλα τα events των interfaces).
	// ΥΛΟΠΟΙΗΣΗ: Η αποστολή τελείωσε: ο ασύρματος είναι ξανά ελεύθερος και, αν υπάρχει κι άλλο μήνυμα στην ουρά, το στέλνουμε.
	event void AggAMSend.sendDone(message_t * msg , error_t err)
	{
		dbg("SRTreeC", "An Agg package sent... %s \n", (err==SUCCESS)?"True":"False");

		// Όπως στο TAG, το μήνυμα στέλνεται μία φορά, χωρίς επιβεβαίωση λήψης (ACK) και χωρίς επαναποστολή.
		AggSendBusy = FALSE;

		if (!(call AggSendQueue.empty()))
		{
			post sendAggTask();
		}
	}
	
	// ΠΡΟΣΘΗΚΗ: Event για το AggReceive.
	// ΥΛΟΠΟΙΗΣΗ: Λήψη δεδομένων συνάθροισης από ένα παιδί. Τα μηνύματα είναι unicast, οπότε φτάνουν εδώ μόνο όσα
	// έχουν προορισμό εμάς, δηλαδή μόνο από τα παιδιά μας. Όπως και στο routing, αντιγράφουμε το μήνυμα στην ουρά λήψης
	// και η επεξεργασία γίνεται στο receiveAggTask().
	event message_t* AggReceive.receive( message_t * msg , void * payload, uint8_t len)
	{
		message_t tmp;
		uint32_t untilFire;

		// Δεχόμαστε δεδομένα μόνο για την τρέχουσα εποχή: είτε λίγο πριν χτυπήσει ο δικός μας EpochTimer (το πολύ 2 slots,
		// τότε στέλνουν τα παιδιά), είτε αφού χτύπησε αλλά δεν έχουμε στείλει ακόμα (aggPending). Ένα μήνυμα που φτάνει
		// αργότερα ανήκει σε εποχή που έχουμε ήδη στείλει: το αγνοούμε, αλλιώς θα μετρούσε λάθος στην επόμενη εποχή.
		untilFire = (call EpochTimer.gett0() + call EpochTimer.getdt()) - call EpochTimer.getNow();
		if (!(call EpochTimer.isRunning()) || (!aggPending && untilFire > 2 * TIMER_SLOT_MILLI))
		{
			dbg("SRTreeC", "LATE Agg package from %u ignored \n", call AggAMPacket.source(msg));
			return msg;
		}

		atomic{
		memcpy(&tmp, msg, sizeof(message_t));
		}
		if (call AggReceiveQueue.enqueue(tmp) == SUCCESS)
		{
			post receiveAggTask();
		}
		else
		{
			dbg("SRTreeC", "AggMsg enqueue failed!!! \n");
		}
		return msg;
	}
	
	// ΑΦΑΙΡΕΣΗ: Το event NotifyReceive.receive() (λήψη NotifyParentMsg).
//	event message_t* Receive.receive(message_t* msg, void* payload, uint8_t len)

	// Όταν λαμβάνουμε ένα μήνυμα, εκτελείται αυτό το event
	event message_t* RoutingReceive.receive( message_t * msg , void * payload, uint8_t len)
	{
		error_t enqueueDone;
		message_t tmp;
		uint16_t msource;
		
		msource =call RoutingAMPacket.source(msg);
		
		dbg("SRTreeC", "### RoutingReceive.receive() start ##### \n");
		// ΑΛΛΑΓΗ: Ήταν '... from %u  %u \n",((RoutingMsg*) payload)->senderID , msource);'. Το senderID δεν υπάρχει πια,
		// τυπώνουμε μόνο το msource (ο αποστολέας από την κεφαλή του πακέτου).
		dbg("SRTreeC", "Something received!!!  from %u \n", msource);
		//dbg("SRTreeC", "Something received!!!\n");
#ifdef PRINTFDBG_MODE		
		// ΑΛΛΑΓΗ: Αφαιρέθηκε το 'npm=%u' / 'sizeof(NotifyParentMsg)', γιατί ο τύπος NotifyParentMsg δεν υπάρχει πια.
		printf("Something Received!!!, len = %u , rm=%u\n",len, sizeof(RoutingMsg));
		printfflush();
#endif
		//call Leds.led1On();
		//call Led1Timer.startOneShot(TIMER_LEDS_MILLI);
		
		//if(len!=sizeof(RoutingMsg))
		//{
			//dbg("SRTreeC","\t\tUnknown message received!!!\n");
//#ifdef PRINTFDBG_MODE
			//printf("\t\t Unknown message received!!!\n");
			//printfflush();
//#endif
			//return msg;
		//}
		
		atomic{
		memcpy(&tmp,msg,sizeof(message_t));
		//tmp=*(message_t*)msg;
		}
		enqueueDone=call RoutingReceiveQueue.enqueue(tmp);
		if(enqueueDone == SUCCESS)
		{
#ifdef PRINTFDBG_MODE
			printf("posting receiveRoutingTask()!!!! \n");
			printfflush();
#endif
			post receiveRoutingTask();
		}
		else
		{
			dbg("SRTreeC","RoutingMsg enqueue failed!!! \n");
#ifdef PRINTFDBG_MODE
			printf("RoutingMsg enqueue failed!!! \n");
			printfflush();
#endif			
		}
		
		//call Leds.led1Off();
		
		dbg("SRTreeC", "### RoutingReceive.receive() end ##### \n");
		return msg;
	}
	
	// ΑΦΑΙΡΕΣΗ: Το event SerialReceive.receive() (σειριακή θύρα).
	
	////////////// Tasks implementations //////////////////////////////
	
	
	task void sendRoutingTask()
	{
		//uint8_t skip;
		uint8_t mlen;
		uint16_t mdest;
		error_t sendDone;
		//message_t radioRoutingSendPkt;
		
#ifdef PRINTFDBG_MODE
		printf("SendRoutingTask(): Starting....\n");
		printfflush();
#endif
		if (call RoutingSendQueue.empty())
		{
			dbg("SRTreeC","sendRoutingTask(): Q is empty!\n");
#ifdef PRINTFDBG_MODE		
			printf("sendRoutingTask():Q is empty!\n");
			printfflush();
#endif
			return;
		}
		
		
		if(RoutingSendBusy)
		{
			dbg("SRTreeC","sendRoutingTask(): RoutingSendBusy= TRUE!!!\n");
#ifdef PRINTFDBG_MODE
			printf(	"sendRoutingTask(): RoutingSendBusy= TRUE!!!\n");
			printfflush();
#endif
			// ΑΦΑΙΡΕΣΗ: 'setLostRoutingSendTask(TRUE);' (νεκρός μηχανισμός 'lost task').
			// Δεν χάνεται τίποτα: το RoutingAMSend.sendDone() θα ξανακάνει post το task, αφού η ουρά δεν είναι άδεια.
			return;
		}
		
		radioRoutingSendPkt = call RoutingSendQueue.dequeue(); // Αφαιρούμε το 1ο μήνυμα από την ουρά
		
		//call Leds.led2On();
		//call Led2Timer.startOneShot(TIMER_LEDS_MILLI);
		mlen= call RoutingPacket.payloadLength(&radioRoutingSendPkt); // Παίρνουμε το μέγεθος του μηνύματος
		mdest=call RoutingAMPacket.destination(&radioRoutingSendPkt); // Παίρνουμε τον αποδέκτη του μηνύματος
		// ΑΛΛΑΓΗ: Ήταν 'if(mlen!=sizeof(RoutingMsg))'. Δεχόμαστε και μέγεθος 0 (αίτηση ένταξης, βλ. JoinTimer.fired()).
		if((mlen!=sizeof(RoutingMsg)) && (mlen!=0))
		{
			dbg("SRTreeC","\t\tsendRoutingTask(): Unknown message!!!\n");
#ifdef PRINTFDBG_MODE
			printf("\t\tsendRoutingTask(): Unknown message!!!!\n");
			printfflush();
#endif
			return;
		}

		// Καλούμε την 'send' για στείλουμε το μήνυμα
		// NOTE: Όταν το μήνυμα σταλεί, θα μου έρθει ένα event. Αυτό δε σημαίνει ότι ο παραλήπτης το έλαβε.
		sendDone=call RoutingAMSend.send(mdest,&radioRoutingSendPkt,mlen);
		
		if ( sendDone== SUCCESS)
		{
			dbg("SRTreeC","sendRoutingTask(): Send returned success!!!\n");
#ifdef PRINTFDBG_MODE
			printf("sendRoutingTask(): Send returned success!!!\n");
			printfflush();
#endif
			setRoutingSendBusy(TRUE);
		}
		else
		{
			dbg("SRTreeC","send failed!!!\n");
#ifdef PRINTFDBG_MODE
			printf("SendRoutingTask(): send failed!!!\n");
#endif
			//setRoutingSendBusy(FALSE);
		}
	}
	// ΑΦΑΙΡΕΣΗ: Το task sendNotifyTask() (αποστολή NotifyParentMsg).
	////////////////////////////////////////////////////////////////////
	//*****************************************************************/
	///////////////////////////////////////////////////////////////////
	/**
	 * dequeues a message and processes it
	 */
	
	task void receiveRoutingTask()
	{
		// ΑΦΑΙΡΕΣΗ: 'message_t tmp;' (το χρησιμοποιούσαν μόνο τα NotifyParentMsg που αφαιρέθηκαν).
		uint8_t len;
		message_t radioRoutingRecPkt;
		
#ifdef PRINTFDBG_MODE
		printf("ReceiveRoutingTask():received msg...\n");
		printfflush();
#endif
		radioRoutingRecPkt= call RoutingReceiveQueue.dequeue(); // Βγάζει ένα μήνυμα από την ουρά
		
		len= call RoutingPacket.payloadLength(&radioRoutingRecPkt);
		
		dbg("SRTreeC","ReceiveRoutingTask(): len=%u \n",len);
#ifdef PRINTFDBG_MODE
		printf("ReceiveRoutingTask(): len=%u!\n",len);
		printfflush();
#endif
		// processing of radioRecPkt
		
		// pos tha xexorizo ta 2 diaforetika minimata???

		// ΠΡΟΣΘΗΚΗ: Μέγεθος 0 = αίτηση ένταξης από γείτονα που δεν έχει πατέρα. Αν εμείς είμαστε στο δέντρο (ρίζα ή κόμβος με
		// πατέρα), ξαναστέλνουμε το routing μήνυμά μας μετά από τυχαία καθυστέρηση (για να μην απαντήσουν όλοι οι γείτονες μαζί).
		// Αν το routing μήνυμά μας είναι ήδη προγραμματισμένο, δεν χρειάζεται να κάνουμε κάτι.
		if (len == 0)
		{
			if ((curdepth != 255) && !(call RoutingMsgTimer.isRunning()))
			{
				dbg("SRTreeC", "NodeID= %d : JoinRequest from %u, sending RoutingMsg again \n", TOS_NODE_ID, call RoutingAMPacket.source(&radioRoutingRecPkt));
				call RoutingMsgTimer.startOneShot(1 + (call Random.rand16() % TIMER_FAST_PERIOD));
			}
			return;
		}
				
		if(len == sizeof(RoutingMsg)) // Σίγουρα θα έχει αυτό το μέγεθος
		{
			// ΑΦΑΙΡΕΣΗ: 'NotifyParentMsg* m;'
			RoutingMsg * mpkt = (RoutingMsg*) (call RoutingPacket.getPayload(&radioRoutingRecPkt,len)); // Παίρνει ένα δείκτη στα δεδομένα του μηνύματος
			
			//if(TOS_NODE_ID >0)
			//{
				//call RoutingMsgTimer.startOneShot(TIMER_PERIOD_MILLI);
			//}
			//
			
			// ΑΛΛΑΓΗ: Στις 2 εκτυπώσεις 'mpkt->senderID' -> 'call RoutingAMPacket.source(&radioRoutingRecPkt)' (το senderID αφαιρέθηκε).
			dbg("SRTreeC" , "receiveRoutingTask():senderID= %d , depth= %d \n", call RoutingAMPacket.source(&radioRoutingRecPkt) , mpkt->depth);
#ifdef PRINTFDBG_MODE
			printf("NodeID= %d , RoutingMsg received! \n",TOS_NODE_ID);
			printf("receiveRoutingTask():senderID= %d , depth= %d \n", call RoutingAMPacket.source(&radioRoutingRecPkt) , mpkt->depth);
			printfflush();
#endif
			if ( (parentID<0)||(parentID>=65535))
			{
				// tote den exei akoma patera
				//NOTE: Ο έξυπνιος τρόπος να βρούμε ποιός είναια υτός που έστειλε το μήνυμα είναι η source (αντί για mpkt->senderID)
				parentID= call RoutingAMPacket.source(&radioRoutingRecPkt);//mpkt->senderID;
				curdepth= mpkt->depth + 1; // Το τρέχον βάθος είναι +1 αυτού που μου έστειλε το μήνυμα
				// ΠΡΟΣΘΗΚΗ: Ο κόμβος μαθαίνει το ερώτημα και την εποχή που διάλεξε η ρίζα.
				// (Αρκεί εδώ, την πρώτη φορά: όλα τα routing μηνύματα έχουν τις ίδιες τιμές.)
				queryType = mpkt->queryType;
				epochSec = mpkt->epochSec;
				dbg("SRTreeC" , "NodeID= %d : learned queryType= %u , epochSec= %u \n", TOS_NODE_ID, queryType, epochSec);

				// ΥΛΟΠΟΙΗΘΗΚΕ (TODO: 'Στο TAG οι κόμβοι χρονοπρογραμματίζονται σύμφωνα με το βάθος τους. Οπότε εδώ που
				// βρίσκουμε το βάθος, μπορούμε να ξεκινάμε έναν timer που θα λέει το πότε λειτουργεί ο κόμβος (startPeriodic)'):
				// Τώρα ξέρουμε το βάθος και την εποχή, οπότε ξεκινάμε τον περιοδικό μετρητή της εποχής (βλ. startEpochTimer()).
				startEpochTimer();
#ifdef PRINTFDBG_MODE
				printf("NodeID= %d : curdepth= %d , parentID= %d \n", TOS_NODE_ID ,curdepth , parentID);
				printfflush();
#endif
				// ΠΡΟΣΘΗΚΗ: Εκτύπωση με dbg (το printf από πάνω τυπώνει μόνο σε πραγματικό hardware),
				// ώστε να φαίνεται στην προσομοίωση το δέντρο που χτίστηκε.
				dbg("SRTreeC" , "NodeID= %d : curdepth= %d , parentID= %d \n", TOS_NODE_ID ,curdepth , parentID);

				// ΑΦΑΙΡΕΣΗ (TODO: 'Εδώ στέλνουμε ένα μήνυμα NotifyParentMsg ... στο TAG αυτό δεν το κάνουμε'):
				// Εδώ ο κόμβος έφτιαχνε ένα NotifyParentMsg (senderID, depth, parentID) και το έβαζε στην NotifySendQueue
				// για τον πατέρα του. Στο TAG ένας κόμβος Α καταλαβαίνει ότι είναι πατέρας του Β όταν λάβει δεδομένα του Β
				// για το query (αφού τα παιδιά στέλνουν δεδομένα μόνο στον πατέρα), οπότε το μήνυμα είναι περιττό.

				// ΥΛΟΠΟΙΗΘΗΚΕ (TODO: 'Κάποιος που έλαβε ένα routing message για πρώτη φορά [...] πρέπει να στείλω
				// αυτό το routing message για να το ακούσουν και οι γείτονές μου'):
				// Η προώθηση γίνεται από τον κώδικα που υπήρχε ήδη λίγο πιο κάτω: ο κόμβος ξεκινάει τον RoutingMsgTimer και,
				// όταν αυτός χτυπήσει (μετά από TIMER_FAST_PERIOD), το RoutingMsgTimer.fired() κάνει broadcast ένα νέο
				// RoutingMsg με το δικό του βάθος. Στο Βήμα 3 το μήνυμα αυτό μεταφέρει πλέον και τα queryType/epochSec
				// (βλ. RoutingMsgTimer.fired()), οπότε το ερώτημα φτάνει σε όλους τους κόμβους μαζί με το δέντρο.

				// ΑΦΑΙΡΕΣΗ: Το 'if (call NotifySendQueue.enqueue(tmp)==SUCCESS) { ... post sendNotifyTask(); }'
				// που έβαζε το NotifyParentMsg στην ουρά αποστολής (συνέχεια της παραπάνω αφαίρεσης).

				// Αν δεν είμαι ο κόμβος 0, ξεκίνα έναν μετρητή για να στείλεις το 'routing message'
				if (TOS_NODE_ID!=0)
				{
					// ΑΛΛΑΓΗ: Ήταν 'call RoutingMsgTimer.startOneShot(TIMER_FAST_PERIOD);'
					// Προστέθηκε τυχαία καθυστέρηση [0, TIMER_FAST_PERIOD). Με σταθερή καθυστέρηση, οι κόμβοι που άκουσαν το
					// ίδιο routing μήνυμα (π.χ. όλα τα παιδιά της ρίζας) το ξαναέστελναν ΤΑΥΤΟΧΡΟΝΑ, τα μηνύματα θα συγκρούονταν
					// και κάποιοι γείτονες δεν θα άκουγαν κανένα.
					call RoutingMsgTimer.startOneShot(TIMER_FAST_PERIOD + (call Random.rand16() % TIMER_FAST_PERIOD));
				}
			}
			else
			{
				
				// ΑΛΛΑΓΗ: Ήταν 'if (( curdepth > mpkt->depth +1) || (mpkt->senderID==parentID))'.
				// Το 2ο σκέλος ('το μήνυμα ήρθε από τον πατέρα μου') αφαιρέθηκε μαζί με το senderID και δεν χρειάζεται:
				//  - Στον αρχικό κώδικα η ρίζα ξανάστελνε routing σε κάθε γύρο, οπότε κάθε επανεκπομπή του πατέρα ανάγκαζε
				//    το παιδί να ξαναστείλει κι αυτό routing (περιττές μεταδόσεις). Τώρα το δέντρο χτίζεται μία φορά (Βήμα 1).
				//  - Ο πατέρας ξαναστέλνει routing μόνο όταν βρει μικρότερο βάθος. Τότε για το παιδί ισχύει ήδη
				//    curdepth = (παλιό βάθος πατέρα)+1 > (νέο βάθος πατέρα)+1, άρα το 1ο σκέλος αρκεί.
				// Έτσι ένας κόμβος αλλάζει πατέρα (και ξαναστέλνει routing) ΜΟΝΟ αν βρει συντομότερο μονοπάτι προς τη ρίζα.
				if ( curdepth > mpkt->depth +1)
				{
					// ΑΦΑΙΡΕΣΗ: 'uint16_t oldparentID = parentID;' (χρειαζόταν μόνο για το NotifyParentMsg προς τον παλιό πατέρα).
					
					parentID= call RoutingAMPacket.source(&radioRoutingRecPkt);//mpkt->senderID;
					curdepth = mpkt->depth + 1;
				
#ifdef PRINTFDBG_MODE
					printf("NodeID= %d : curdepth= %d , parentID= %d \n", TOS_NODE_ID ,curdepth , parentID);
					printfflush();
#endif					
					// ΠΡΟΣΘΗΚΗ: Εκτύπωση με dbg της αλλαγής πατέρα (για να φαίνεται στην προσομοίωση).
					dbg("SRTreeC" , "NodeID= %d : NEW curdepth= %d , parentID= %d \n", TOS_NODE_ID ,curdepth , parentID);

					// ΠΡΟΣΘΗΚΗ: Το βάθος άλλαξε, άρα αλλάζει και η στιγμή που λειτουργεί ο κόμβος μέσα στην εποχή.
					// Ξαναξεκινάμε τον μετρητή (το startPeriodicAt αντικαθιστά την προηγούμενη ρύθμιση).
					startEpochTimer();
					
					// ΑΦΑΙΡΕΣΗ: Τα 2 NotifyParentMsg που στέλνονταν εδώ, ένα στον παλιό πατέρα και ένα στον νέο.
					// Στο TAG δεν χρειάζονται. Επιπλέον η συνθήκη του πρώτου,
					// '(oldparentID<65535) || (oldparentID>0) || (oldparentID==parentID)', ήταν πάντα αληθής,
					// οπότε στελνόταν μήνυμα ακόμα και όταν ο πατέρας δεν είχε αλλάξει.
					
					if (TOS_NODE_ID!=0)
					{
						// ΑΛΛΑΓΗ: Ίδια τυχαία καθυστέρηση με παραπάνω (ήταν 'startOneShot(TIMER_FAST_PERIOD)').
						call RoutingMsgTimer.startOneShot(TIMER_FAST_PERIOD + (call Random.rand16() % TIMER_FAST_PERIOD));
					}
				}
				
				
			}
		}
		else
		{
			dbg("SRTreeC","receiveRoutingTask():Empty message!!! \n");
#ifdef PRINTFDBG_MODE
			printf("receiveRoutingTask():Empty message!!! \n");
			printfflush();
#endif
			// ΑΦΑΙΡΕΣΗ: 'setLostRoutingRecTask(TRUE);' (νεκρός μηχανισμός 'lost task'). Το μήνυμα απλά αγνοείται.
			return;
		}
		
	}


////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////
////////////////////////////////////////////////////////////////////////	
	
	 
	// ΑΦΑΙΡΕΣΗ: Το task receiveNotifyTask(). Επεξεργαζόταν τα NotifyParentMsg: οι κλάδοι 'προσθήκη/διαγραφή παιδιού'
	// ήταν κενοί, η ρίζα τα έστελνε στο PC μέσω σειριακής, και οι υπόλοιποι κόμβοι τα προωθούσαν στον πατέρα τους
	// μέχρι τη ρίζα (πολλές περιττές μεταδόσεις).
	

	////////////////////////////////////////////////////////////////////////
	// ΠΡΟΣΘΗΚΗ: Βγάζει ένα μήνυμα συνάθροισης από την ουρά και το στέλνει στον πατέρα (ίδια λογική με το sendRoutingTask()).
	task void sendAggTask()
	{
		uint8_t mlen;
		uint16_t mdest;

		if (call AggSendQueue.empty())
		{
			return;
		}
		if (AggSendBusy)
		{
			// Θα ξαναγίνει post από το AggAMSend.sendDone(), αφού η ουρά δεν είναι άδεια.
			return;
		}

		radioAggSendPkt = call AggSendQueue.dequeue();
		mlen = call AggPacket.payloadLength(&radioAggSendPkt);
		mdest = call AggAMPacket.destination(&radioAggSendPkt);

		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'if (mlen != aggMsgLength())'. Όλα τα ερωτήματα στέλνουν πλέον SecureAggMsg.
		if (mlen != sizeof(SecureAggMsg))
		{
			dbg("SRTreeC", "sendAggTask(): Unknown message!!! \n");
			return;
		}

		if (call AggAMSend.send(mdest, &radioAggSendPkt, mlen) == SUCCESS)
		{
			AggSendBusy = TRUE;
			dbg("Messages", "epoch= %u node= %u to= %u bytes= %u \n", roundCounter, TOS_NODE_ID, mdest, mlen);
		}
		else
		{
			dbg("SRTreeC", "sendAggTask(): send failed!!! \n");
		}
	}

	// ΠΡΟΣΘΗΚΗ: Βγάζει ένα μήνυμα από την ουρά λήψης και προσθέτει το μερικό αποτέλεσμα του παιδιού
	// στο μερικό αποτέλεσμα της τρέχουσας εποχής.
	// [Μέρος 2] ΑΛΛΑΓΗ: Ολόκληρο το σώμα. Πριν, ανάλογα με το queryType, πρόσθετε τα ακρυπτογράφητα sum/sumSq/count του
	// παιδιού στα childSum/childSumSq/childCount (ή κρατούσε το max στο childMax). Τώρα (Φάση Συνένωσης M του SIES):
	//   1. Ελέγχει ότι το PSR είναι της εποχής που συλλέγουμε αυτή τη στιγμή (πεδίο epoch).
	//   2. childPsrSum = (childPsrSum + PSR_παιδιού) mod p       (πρόσθεση κρυπτογραφημένων, χωρίς αποκρυπτογράφηση)
	//   3. childBitmap = childBitmap OR bitmap_παιδιού           (ποιοι κόμβοι περιέχονται πλέον στο άθροισμα)
	task void receiveAggTask()
	{
		message_t radioAggRecPkt;
		uint8_t len;
		uint8_t i;
		uint8_t expectedEpoch;
		uint8_t psrBytes[32];
		SecureAggMsg* smsg;
		mpz_t childPsr;
		// [Μέρος 2] ΑΦΑΙΡΕΣΗ: 'SumAggMsg* sumMsg; AvgAggMsg* avgMsg; VarAggMsg* varMsg; MaxAggMsg* maxMsg;'

		radioAggRecPkt = call AggReceiveQueue.dequeue();
		len = call AggPacket.payloadLength(&radioAggRecPkt);

		// Όλοι ξέρουμε το queryType, άρα και το μέγεθος του μηνύματος που περιμένουμε.
		// [Μέρος 2] ΑΛΛΑΓΗ: Ήταν 'if (len != aggMsgLength())'. Όλα τα ερωτήματα στέλνουν πλέον SecureAggMsg.
		if (len != sizeof(SecureAggMsg))
		{
			dbg("SRTreeC", "receiveAggTask(): Unknown message (len= %u)!!! \n", len);
			return;
		}
		smsg = (SecureAggMsg*) (call AggPacket.getPayload(&radioAggRecPkt, len));

		// 1. [Μέρος 2] ΠΡΟΣΘΗΚΗ: Έλεγχος εποχής. Το παιδί (βάθος d+1) λειτουργεί ΠΡΙΝ από εμάς (βάθος d), άρα:
		//    - αν δεν έχει χτυπήσει ακόμα ο δικός μας EpochTimer (aggPending = FALSE), το παιδί είναι ήδη στην εποχή
		//      roundCounter+1, ενώ εμείς ακόμα στη roundCounter,
		//    - αν έχει χτυπήσει και περιμένουμε να στείλουμε (aggPending = TRUE), είμαστε και οι δύο στη roundCounter.
		//    Η ρίζα δεν έχει ποτέ aggPending = TRUE (αποτιμά αμέσως στο EpochTimer.fired()), άρα περιμένει roundCounter+1.
		//    Ένα PSR άλλης εποχής έχει κρυπτογραφηθεί με άλλα K_t, k_{i,t}: αν το προσθέταμε, θα χαλούσε το άθροισμα
		//    (και ο έλεγχος ακεραιότητας στη ρίζα θα αποτύγχανε). Συμπληρώνει τον χρονικό έλεγχο του AggReceive.receive().
		expectedEpoch = aggPending ? (uint8_t)roundCounter : (uint8_t)(roundCounter + 1);
		if (smsg->epoch != expectedEpoch)
		{
			dbg("SRTreeC", "receiveAggTask(): PSR of epoch %u from %u ignored (expected epoch %u) \n",
				(unsigned int)smsg->epoch, call AggAMPacket.source(&radioAggRecPkt), expectedEpoch);
			return;
		}

		// 2. [Μέρος 2] ΠΡΟΣΘΗΚΗ: childPsrSum = (childPsrSum + PSR_παιδιού) mod p
		for (i = 0; i < SIES_KEY_BYTES; i++)
		{
			psrBytes[i] = smsg->psr[i];
		}
		mpz_init(childPsr);
		bytesToMpz(childPsr, psrBytes, SIES_KEY_BYTES);
		mpz_add(childPsrSum, childPsrSum, childPsr);
		mpz_mod(childPsrSum, childPsrSum, p_mpz);
		mpz_clear(childPsr);

		// 3. [Μέρος 2] ΠΡΟΣΘΗΚΗ: childBitmap |= bitmap του παιδιού (οι κόμβοι του υποδέντρου του παιδιού)
		for (i = 0; i < SIES_BITMAP_BYTES; i++)
		{
			childBitmap[i] |= smsg->bitmap[i];
		}

		dbg("SRTreeC", "receiveAggTask(): PSR of epoch %u from child %u merged \n", (unsigned int)smsg->epoch, call AggAMPacket.source(&radioAggRecPkt));
	}


}
