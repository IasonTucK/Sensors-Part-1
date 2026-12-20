#include <stdio.h>
#include <string.h>
#include <stdint.h>
#include <gmp.h>

int main() {
  mpz_t num1, num2, base, prime, test;
  uint8_t buffer[32];
  unsigned int value = 42;
  unsigned int share = 57;
  int exponent = 4;

  // Initialize variables at the start. Clear their memory at the end
  mpz_init(num1);
  mpz_init(num2);
  mpz_init(test);
  mpz_init(base);
  mpz_init(prime);

  mpz_init_set_ui(num1, value); // Initialize using an unsigned int (ui)
  mpz_init_set_ui(num2, share); // Initialize using an unsigned int (ui)

  gmp_printf("num1 = %Zd\n", num1);

  memset(buffer, 0, sizeof(buffer)); // zero out all elements
  mpz_export(buffer, NULL, -1, 1, -1, 0, num1);

  printf("Byte array: ");
  for (int i=0; i < sizeof(buffer); i++)
    printf("%02x", buffer[i]);
  printf("\n");

  mpz_import(test, sizeof(buffer), -1, 1, -1, 0, buffer);
  gmp_printf("Restored num = %Zd\n", test);

  mpz_mul_2exp(num1, num1, exponent); // Set num1 = num1 * 2^exponent
  gmp_printf("After shifting, num1 = %Zd\n", num1);

  mpz_add(num1, num1, num2); // Set num1 = num1 + num2
  gmp_printf("After addition, num1 = %Zd\n", num1);


  memset(buffer, 0, sizeof(buffer)); // zero out all elements
  mpz_export(buffer, NULL, -1, 1, -1, 0, num1);

  printf("Byte array: ");
  for (int i=0; i < sizeof(buffer); i++)
    printf("%02x", buffer[i]);
  printf("\n");

  mpz_import(test, sizeof(buffer), -1, 1, -1, 0, buffer);
  gmp_printf("Restored num = %Zd\n", test);


  // Now let's find a prime number larger than 2^31
  mpz_ui_pow_ui(base, 2, 31); // base = 2^31
  mpz_nextprime(prime, base); // store at prime the first prime number 
                              // larger than base 

  gmp_printf("The prime number chosen is %Zd\n", prime);

  // always clear the memory at the end
  mpz_clear(num1);
  mpz_clear(num2);
  mpz_clear(test);
  mpz_clear(base);
  mpz_clear(prime);

  return 1;
}
