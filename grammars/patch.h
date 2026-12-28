extern int probe_target, probe_skip;
#undef START_LEXER
#define START_LEXER() bool result = false; UNUSED bool skip = false; UNUSED bool eof = false; UNUSED int32_t lookahead = lexer->lookahead;
#undef ADVANCE
#define ADVANCE(v) { probe_target = (v); return result; }
#undef SKIP
#define SKIP(v) { probe_target = (v); probe_skip = 1; return result; }
#undef ADVANCE_MAP
#define ADVANCE_MAP(...) { static const uint16_t map[] = { __VA_ARGS__ }; for (uint32_t i = 0; i < sizeof(map)/sizeof(map[0]); i += 2) if (map[i] == lookahead) { probe_target = map[i+1]; return result; } }
