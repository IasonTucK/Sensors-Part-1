#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <gmp.h>
#include <openssl/hmac.h>

int main() {
  char local_key[32];
  char local_epoch_key[32];
  char secret_share[20];
  mpz_t num1;

  uint8_t nodeid = 5;
  uint8_t epoch = 10;
  unsigned int key_len = 32;
  unsigned int secret_share_len = 20;

  memset(local_epoch_key, 0, sizeof(local_epoch_key)); // zero out all elements
  memset(secret_share, 0, sizeof(secret_share)); // zero out all elements

  sprintf(local_key, "Local key for node %u", nodeid);
 
  // compute k_{i,epoch} = HMAC236(local_key, epoch) 
  HMAC(EVP_sha256(), local_key, sizeof(local_key), 
                     (uint8_t *)&epoch, sizeof(epoch), 
                     local_epoch_key, &key_len);

  

  // compute HMAC(local_epoch_key, epoch) 
  HMAC(EVP_sha1(), local_epoch_key, sizeof(local_epoch_key), 
                   (uint8_t *)&epoch, sizeof(epoch), 
                   secret_share, &secret_share_len);

  // Initialize variables at the start. Clear their memory at the end
  mpz_init(num1);

  mpz_import(num1, sizeof(local_epoch_key), -1, 1, -1, 0, local_epoch_key);
  gmp_printf("num1 = %Zd\n", num1);

  // always clear the memory at the end
  mpz_clear(num1);

  return 1;
}
