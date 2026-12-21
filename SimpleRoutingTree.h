#ifndef SIMPLEROUTINGTREE_H
#define SIMPLEROUTINGTREE_H

/*
Όταν θέλουμε να στείλουμε κάποιο μήνυμα, θα πρέπει να ορίσουμε κάπου ένα 'active message ID' (ακέραιος), το οποίο μπαίνει στην κεφαλή του μηνύματος. όταν ένας κόμβος θα λάβει το μήνυμα, θα πετάξει ένα 'eventReceived' για αυτό το 'active message ID'.
Στο enum ορίζουμε τα διαθέσιμα 'active message IDs'. Πρέπει να είναι μοναδικά των 8-bits (δλδ μέχρι 255)
*/

enum{
	/*
	Η ουρά των μηνυμάτων ενός κόμβου είναι:
	1) Το πολύ 5 προς αποστολή (αν και πρακτικά θα έχω μόνο 1)
	2) Το πολύ 16 προς παραλαβή
	*/
	SENDER_QUEUE_SIZE=5,
	RECEIVER_QUEUE_SIZE=16,

	AM_ROUTINGMSG=22,

	AM_AGGREGATEMSG = 23, // Νέο 'active message ID'

	/* Μεταβλητές για κάποιους μετρητές. Οι μετρητές είναι σε milliseconds.
	   ΠΡΟΣΟΧΗ: 1sec = 1024 μονάδες
	*/
	TIMER_FAST_PERIOD=205, // 1/5 second
	TIMER_LEDS_MILLI=1024, // 1 second

	// Το χρονικό παράθυρο (slot) κάθε επιπέδου του δέντρου μέσα στην εποχή (~0.1 sec).
	TIMER_SLOT_MILLI=100,

	// Αίτηση ένταξης στο δέντρο (JoinRequest): αν ένας κόμβος δεν έχει πατέρα JOIN_WAIT_MILLI μετά το boot,
	// ζητάει από τους γείτονες να ξαναστείλουν routing μήνυμα (το πολύ JOIN_MAX_TRIES φορές).
	JOIN_WAIT_MILLI=3072,
	JOIN_MAX_TRIES=3,

	// Ο κόμβος με ID i αντιστοιχεί στο bit i του πεδίου 'bitmap' του SecureAggMsg (8 bytes = 64 bits),
	// οπότε τα IDs των κόμβων πρέπει να είναι 0..63.
	MAX_NODES=64,

	// [Μέρος 2] ΠΡΟΣΘΗΚΗ: Μεγέθη (σε bytes) των κρυπτογραφικών ποσοτήτων του SIES.
	SIES_KEY_BYTES=32,   // K, k_i, K_t, k_{i,t}, p και PSR: 32 bytes (HMAC-SHA256 / διαφάνειες του μαθήματος)
	SIES_SS_BYTES=20,    // secret share ss_{i,t}: 20 bytes (HMAC-SHA1)
	SIES_BITMAP_BYTES=8, // 64 bits, ένα για κάθε πιθανό κόμβο

	// Αποτελέσματα του ελέγχου της ρίζας (siesEvaluate() στο SRTreeC.nc).
	SIES_OK=0,            // Ο έλεγχος ακεραιότητας πέρασε: το αποτέλεσμα γίνεται δεκτό
	SIES_ERR_INTEGRITY=1, // Τα bytes 10..31 του αποκρυπτογραφημένου μηνύματος != Σss_{i,t} (αλλοίωση/παλιό ή χαμένο PSR)
	SIES_ERR_FIELDS=2,    // Τα πεδία δεν συμφωνούν με το ερώτημα (π.χ. COUNT != πλήθος κόμβων του bitmap)
	SIES_ERR_KEY=3,       // Το K_t δεν αντιστρέφεται mod p (πρακτικά αδύνατο)
};

typedef nx_struct RoutingMsg
{
	nx_uint8_t queryType; // 1=SECURE SUM, 2=SECURE AVG, 3=SECURE VARIANCE)
	nx_uint8_t epochSec;
	nx_uint8_t depth;
} RoutingMsg;


//   - epoch:  Η εποχή t στην οποία ανήκει το PSR. Ο πατέρας προσθέτει ένα PSR μόνο αν είναι της εποχής που
//             συλλέγει εκείνη τη στιγμή. Ένα PSR άλλης εποχής έχει κρυπτογραφηθεί με άλλα κλειδιά (K_t, k_{i,t}),
//             οπότε αν προστεθεί θα χαλάσει την αποκρυπτογράφηση στη ρίζα.
//   - bitmap: Ποιοι κόμβοι έχουν συνεισφέρει το PSR τους σε αυτό το (μερικό) άθροισμα: bit i = 1 για τον κόμβο i.
//             Η ρίζα χρειάζεται το ΑΚΡΙΒΕΣ σύνολο των κόμβων που συμμετείχαν, για να υπολογίσει τα Σk_{i,t} και Σss_{i,t}      
//             Το bitmap στέλνεται χωρίς κρυπτογράφηση: αν κάποιος το αλλοιώσει, η ρίζα θα αθροίσει λάθος secret shares
//             και ο έλεγχος ακεραιότητας θα αποτύχει.
//   - psr:    Το κρυπτογραφημένο (μερικό) άθροισμα PSR = Σ (K_t * m_{i,t} + k_{i,t}) mod p, 32 bytes, big-endian.
typedef nx_struct SecureAggMsg {
	nx_uint8_t epoch;
	nx_uint8_t bitmap[SIES_BITMAP_BYTES];
	nx_uint8_t psr[SIES_KEY_BYTES];
} SecureAggMsg;

#endif
