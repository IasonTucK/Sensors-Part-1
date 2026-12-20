COMPONENT=SRTreeAppC
include $(TINYOS_ROOT_DIR)/Makefile.include
BUILD_EXTRA_DEPS += NotifyParentMsg.class NotifyParentMsg.java
CLEAN_EXTRA= *.class NotifyParentMsg.java


#BOOTLOADER=tosboot


CFLAGS += -DSERIAL_EN
#CFLAGS += -I$(TOSDIR)/lib/printf -DPRINTFDBG_MODE

# Μέγεθος δεδομένων μηνύματος: SecureAggMsg = epoch (1) + bitmap (8) + psr (32) = 41 bytes
CFLAGS += -DTOSH_DATA_LENGTH=41

# Επίδειξη αλλοίωσης PSR (κόμβος 1, εποχή 3)
#CFLAGS += -DSIES_ATTACK_DEMO

NotifyParentMsg.class: $(wildcard *.java) NotifyParentMsg.java
	javac *.java
NotifyParentMsg.java:
	mig java -target=null -java-classname=NotifyParentMsg SimpleRoutingTree.h NotifyParentMsg -o $@
