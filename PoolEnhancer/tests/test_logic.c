// Host test for PoolEnhancerLogic.h (no UIKit, plain C).
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "../src/PoolEnhancerLogic.h"

static void test_parse(void) {
    uint64_t v = 12345;
    assert(pe_parse_amount("123", 3, &v) && v == 123);
    assert(pe_parse_amount("0", 1, &v) && v == 0);
    assert(pe_parse_amount("12,345", 6, &v) && v == 12345);
    assert(pe_parse_amount(" 7 777 ", 7, &v) && v == 7777);
    assert(pe_parse_amount("1_000", 5, &v) && v == 1000);
    assert(!pe_parse_amount("", 0, &v));
    assert(!pe_parse_amount(",,,", 3, &v));
    assert(!pe_parse_amount("12a", 3, &v));
    assert(!pe_parse_amount("-5", 2, &v));
    assert(!pe_parse_amount("1.5", 3, &v));
    assert(!pe_parse_amount(NULL, 3, &v));
    assert(!pe_parse_amount("5", 1, NULL));
    /* saturation, no overflow */
    assert(pe_parse_amount("99999999999999999999999999", 26, &v) && v == PE_MAX_COINS);
    assert(pe_parse_amount("1000000000000000", 16, &v) && v == PE_MAX_COINS);
    assert(pe_parse_amount("999999999999999", 15, &v) && v == 999999999999999ULL);
    assert(pe_parse_amount("1000000000000001", 16, &v) && v == PE_MAX_COINS);
}

static void test_add(void) {
    assert(pe_saturating_add(5, 7) == 12);
    assert(pe_saturating_add(0, 0) == 0);
    assert(pe_saturating_add(PE_MAX_COINS - 1, 5) == PE_MAX_COINS);
    assert(pe_saturating_add(PE_MAX_COINS, 1) == PE_MAX_COINS);
    assert(pe_saturating_add(PE_MAX_COINS, PE_MAX_COINS) == PE_MAX_COINS);
    assert(pe_saturating_add(10, PE_MAX_COINS - 10) == PE_MAX_COINS);
    assert(pe_saturating_add(10, PE_MAX_COINS - 11) == PE_MAX_COINS - 1);
}

static void test_clamp(void) {
    assert(pe_clamp_cue_stat(0) == 0);
    assert(pe_clamp_cue_stat(7) == 7);
    assert(pe_clamp_cue_stat(13) == 13);
    assert(pe_clamp_cue_stat(14) == 13);
    assert(pe_clamp_cue_stat(0xFFFFFFFFu) == 13);
}

static void test_coin_rules(void) {
    assert(pe_has_enough_coins(100, 100));
    assert(pe_has_enough_coins(101, 100));
    assert(!pe_has_enough_coins(99, 100));
    assert(pe_has_enough_coins(0, 0));
    assert(!pe_has_enough_coins(0, 1));
    assert(pe_should_warn_local_coins(101, 100));
    assert(pe_should_warn_local_coins(PE_MAX_COINS, 0));
    assert(!pe_should_warn_local_coins(100, 100));
    assert(!pe_should_warn_local_coins(99, 100));
    assert(!pe_should_warn_local_coins(0, 0));
}

static void test_entry_rules(void) {
    /* Force entry ON lets the client send the request even if real coins are low. */
    assert(pe_client_allows_entry(true, false));
    assert(pe_client_allows_entry(true, true));
    assert(pe_client_allows_entry(false, true));
    assert(!pe_client_allows_entry(false, false));
    /* Server code 2 with Force entry ON selects the local-game fallback. */
    assert(pe_use_offline_fallback(true, PE_QUEUE_RESULT_NOT_ENOUGH_COINS));
    assert(!pe_use_offline_fallback(false, PE_QUEUE_RESULT_NOT_ENOUGH_COINS));
    assert(!pe_use_offline_fallback(true, 0));
    assert(!pe_use_offline_fallback(true, 4));
    assert(!pe_use_offline_fallback(true, 5));
    assert(!pe_use_offline_fallback(true, PE_QUEUE_RESULT_UNKNOWN));
    /* Server reject needs result code 2 and a fresh reply. */
    assert(pe_classify_coins_popup(PE_QUEUE_RESULT_NOT_ENOUGH_COINS, 0) == PE_POPUP_SOURCE_SERVER_REJECT);
    assert(pe_classify_coins_popup(PE_QUEUE_RESULT_NOT_ENOUGH_COINS, 5000) == PE_POPUP_SOURCE_SERVER_REJECT);
    assert(pe_classify_coins_popup(PE_QUEUE_RESULT_NOT_ENOUGH_COINS, 5001) == PE_POPUP_SOURCE_CLIENT_BLOCK);
    assert(pe_classify_coins_popup(0, 10) == PE_POPUP_SOURCE_CLIENT_BLOCK);
    assert(pe_classify_coins_popup(4, 10) == PE_POPUP_SOURCE_CLIENT_BLOCK);
    assert(pe_classify_coins_popup(PE_QUEUE_RESULT_UNKNOWN, 10) == PE_POPUP_SOURCE_CLIENT_BLOCK);
}

static void test_level_rule(void) {
    assert(pe_should_force_max_level(true, 1));
    assert(pe_should_force_max_level(true, 0));
    assert(!pe_should_force_max_level(true, PE_MAX_LEVEL));
    assert(!pe_should_force_max_level(false, 1));
}

static void test_format(void) {
    char b[40];
    pe_format_grouped(0, b, sizeof(b));
    assert(strcmp(b, "0") == 0);
    pe_format_grouped(999, b, sizeof(b));
    assert(strcmp(b, "999") == 0);
    pe_format_grouped(1000, b, sizeof(b));
    assert(strcmp(b, "1,000") == 0);
    pe_format_grouped(1234567, b, sizeof(b));
    assert(strcmp(b, "1,234,567") == 0);
    pe_format_grouped(PE_MAX_COINS, b, sizeof(b));
    assert(strcmp(b, "1,000,000,000,000,000") == 0);
    /* truncation is bounded and NUL-terminated */
    char small[5];
    memset(small, 'X', sizeof(small));
    size_t n = pe_format_grouped(1234567, small, sizeof(small));
    assert(n == 4 && small[4] == '\0' && strcmp(small, "1,23") == 0);
    char one[1];
    one[0] = 'X';
    assert(pe_format_grouped(123, one, 1) == 0 && one[0] == '\0');
    assert(pe_format_grouped(123, NULL, 0) == 0);
}

int main(void) {
    test_parse();
    test_add();
    test_clamp();
    test_coin_rules();
    test_entry_rules();
    test_level_rule();
    test_format();
    printf("PoolEnhancer logic tests: ALL PASSED\n");
    return 0;
}
