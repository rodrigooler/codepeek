/* parser.c -> .bstb v2 on stdout. Lexer DFA is recovered by probing lex_fn per state/codepoint. */
#include "parser.c"
#include <stdio.h>
#include <string.h>
#define LANG_CAT_(a) tree_sitter_##a
#define LANG_CAT(a) LANG_CAT_(a)

static unsigned char *o; static size_t on, oc;
static void p8(unsigned v){ if(on==oc){oc=oc*2+4096;o=realloc(o,oc);} o[on++]=v; }
static void p16(unsigned v){p8(v&255);p8(v>>8&255);}
static void p32(uint32_t v){p16(v&65535);p16(v>>16);}
static void pstr(const char*s){ size_t n=s?strlen(s):0; p16(n); for(size_t i=0;i<n;i++)p8((unsigned char)s[i]); }
typedef struct { uint8_t *d; size_t n,c; } B;

/* probe */
typedef struct { TSLexer l; bool is_eof; } M;
static void m_adv(TSLexer*l,bool s){(void)l;(void)s;}
static void m_mark(TSLexer*l){(void)l;}
static bool m_eof(const TSLexer*l){return ((const M*)l)->is_eof;}
int probe_target; int probe_skip;
static int step(bool(*fn)(TSLexer*,TSStateId), int s, int32_t c, bool eof, int *acc){
  M m; memset(&m,0,sizeof m); m.l.lookahead=c; m.is_eof=eof; m.l.advance=m_adv; m.l.mark_end=m_mark; m.l.eof=m_eof; m.l.result_symbol=65535;
  probe_target=-1; probe_skip=0;
  bool r=fn(&m.l,(TSStateId)s);
  *acc = r? m.l.result_symbol : 65535;
  return probe_target<0 ? 65535 : (probe_target | (probe_skip?0x8000:0));
}
typedef struct { uint32_t lo,hi; uint16_t a; } R;
static uint32_t n_states, n_runs, n_ranges; static size_t dfa_sizes[3];
static void dfa(bool(*fn)(TSLexer*,TSStateId), uint32_t need){
  static uint8_t seen[65536]; static int q[65536]; memset(seen,0,sizeof seen); int qh=0,qt=0;
  uint16_t *acc=malloc(32768*2),*eofa=malloc(32768*2); uint32_t *rs=calloc(32768,4),*rl=calloc(32768,4),*as=calloc(32768,4),*al=calloc(32768,4);
  R *runs=NULL,*rng=NULL; size_t nr=0,cr=0,nu=0,cu=0; uint32_t maxs=0;
  for(uint32_t i=0;i<need;i++){seen[i]=1;q[qt++]=i;}
#define PUSH(t) do{ if((t)!=65535){int x=(t)&0x7fff; if(!seen[x]){seen[x]=1;q[qt++]=x;}} }while(0)
#define ADD(v,n,c,lo_,hi_,a_) do{ if(n==c){c=c*2+1024;v=realloc(v,c*sizeof(R));} v[n].lo=lo_;v[n].hi=hi_;v[n].a=a_;n++; }while(0)
  for(uint32_t i=0;i<32768;i++){acc[i]=65535;eofa[i]=65535;}
  while(qh<qt){
    int s=q[qh++], a; if((uint32_t)s+1>maxs)maxs=s+1;
    int e=step(fn,s,0,true,&a); eofa[s]=e; PUSH(e);
    as[s]=nr; rs[s]=nu;
    int prev=65535; uint32_t lo=0; int acc_s=65535;
    for(uint32_t c=0;c<=128;c++){
      int t=65535; if(c<128){t=step(fn,s,c,false,&a); if(a!=65535)acc_s=a; PUSH(t);}
      if(t!=prev){ if(prev!=65535)ADD(runs,nr,cr,lo,c-1,prev); prev=t; lo=c; }
    }
    prev=65535;
    for(uint32_t c=128;c<=0x110000;c++){
      int t=65535; if(c<0x110000){t=step(fn,s,c,false,&a); PUSH(t);}
      if(t!=prev){ if(prev!=65535)ADD(rng,nu,cu,lo,c-1,prev); prev=t; lo=c; }
    }
    acc[s]=acc_s; al[s]=nr-as[s]; rl[s]=nu-rs[s];
  }
  n_states=maxs; n_runs=nr; n_ranges=nu;
  for(uint32_t s=0;s<maxs;s++){ p16(acc[s]);p16(eofa[s]);p16(rl[s]?65534:65535);p16(0);p32(rs[s]);p32(rl[s]);p32(as[s]);p32(al[s]); }
  for(size_t i=0;i<nr;i++){p8(runs[i].lo);p8(runs[i].hi);p16(runs[i].a);}
  for(size_t i=0;i<nu;i++){p32(rng[i].lo);p32(rng[i].hi);p16(rng[i].a);p16(0);}
}

int main(void){
  const TSLanguage *L=LANG_CAT(LANG)();
  uint32_t sc=L->symbol_count, al=L->alias_count, tot=sc+al, st=L->state_count, lst=L->large_state_count, tc=L->token_count;
  uint32_t etc=L->external_token_count, pid=L->production_id_count, mas=L->max_alias_sequence_length;
  uint32_t hdr[26]={0};
  /* small table extent + max action index */
  uint32_t stl=0, amax=0;
  for(uint32_t s=0;s<lst;s++) for(uint32_t y=0;y<tc;y++){ uint32_t v=L->parse_table[s*sc+y]; if(v>amax)amax=v; }
  for(uint32_t s=0;s<st-lst;s++){
    uint32_t i=L->small_parse_table_map[s], g=L->small_parse_table[i++];
    while(g--){ uint32_t v=L->small_parse_table[i++], n=L->small_parse_table[i++];
      for(uint32_t k=0;k<n;k++){ uint32_t y=L->small_parse_table[i++]; if(y<tc && v>amax)amax=v; } }
    if(i>stl)stl=i;
  }
  uint32_t ac=amax+1+L->parse_actions[amax].entry.count;
  uint32_t fme=0; if(L->field_count) for(uint32_t i=0;i<pid;i++){ uint32_t e=L->field_map_slices[i].index+L->field_map_slices[i].length; if(e>fme)fme=e; }
  /* header placeholder */
  for(int i=0;i<112;i++)p8(0);
#if LANGUAGE_VERSION >= 15
  pstr(L->name);
#else
  pstr(LANG_NAME);
#endif
  uint32_t rle=0; for(uint32_t i=0,n=lst*sc;i<n;){ if(L->parse_table[i]){p16(L->parse_table[i++]);rle++;} else { uint32_t c=0; while(i<n&&!L->parse_table[i]&&c<65535){i++;c++;} p16(0);p16(c);rle+=2; } }
  for(uint32_t s=0;s<st-lst;s++)p32(L->small_parse_table_map[s]);
  for(uint32_t i=0;i<stl;i++)p16(L->small_parse_table[i]);
  for(uint32_t i=0;i<tot;i++){ TSSymbolMetadata m=L->symbol_metadata[i]; p8((m.visible?1:0)|(m.named?2:0)); }
  for(uint32_t i=0;i<tot;i++)pstr(L->symbol_names[i]);
  for(uint32_t i=0;i<=L->field_count;i++)pstr(i&&L->field_count?L->field_names[i]:"");
  for(uint32_t i=0;i<pid;i++){ p16(L->field_count?L->field_map_slices[i].index:0); p16(L->field_count?L->field_map_slices[i].length:0); }
  for(uint32_t i=0;i<fme;i++){ TSFieldMapEntry e=L->field_map_entries[i]; p16(e.field_id);p8(e.child_index);p8(e.inherited); }
  for(uint32_t i=0;i<pid*mas;i++)p16(mas?L->alias_sequences[i]:0);
  uint32_t lmax=0, emax=0;
  for(uint32_t s=0;s<st;s++){ uint16_t lx=L->lex_modes[s].lex_state, ex=L->lex_modes[s].external_lex_state, rw=0;
#if LANGUAGE_VERSION >= 15
    rw=L->lex_modes[s].reserved_word_set_id;
#endif
    p16(lx);p16(ex);p16(rw); if(lx!=65535&&lx+1u>lmax)lmax=lx+1; if(ex>emax)emax=ex; }
  uint8_t *is_hdr=calloc(ac,1); for(uint32_t i=0;i<ac;){ is_hdr[i]=1; i+=1+L->parse_actions[i].entry.count; }
  for(uint32_t i=0;i<ac;i++){ p32(is_hdr[i]?i+1:0); p8(is_hdr[i]?L->parse_actions[i].entry.count:0); p8(is_hdr[i]?L->parse_actions[i].entry.reusable:0); p16(0); }
  for(uint32_t i=0;i<ac;i++){ const TSParseAction *a=&L->parse_actions[i].action;
    if(is_hdr[i]){p8(3);p8(0);p16(0);p16(0);p16(0);continue;}
    switch(a->type){
      case TSParseActionTypeShift: p8(0);p8((a->shift.extra?1:0)|(a->shift.repetition?2:0));p16(a->shift.extra?0:a->shift.state);p16(0);p16(0);break;
      case TSParseActionTypeReduce: p8(1);p8(a->reduce.child_count);p16(a->reduce.symbol);p16(a->reduce.production_id);p16((uint16_t)a->reduce.dynamic_precedence);break;
      case TSParseActionTypeAccept: p8(2);p8(0);p16(0);p16(0);p16(0);break;
      default: p8(3);p8(0);p16(0);p16(0);p16(0);
    } }
  dfa(L->lex_fn,lmax); uint32_t ls=n_states,lr=n_runs,lu=n_ranges;
  uint32_t ks=0,kr=0,ku=0; if(L->keyword_capture_token){ dfa(L->keyword_lex_fn,1); ks=n_states;kr=n_runs;ku=n_ranges; }
  uint32_t els=0;
  if(etc){ els=emax+1; for(uint32_t i=0;i<etc;i++)p16(L->external_scanner.symbol_map[i]); for(uint32_t i=0;i<els*etc;i++)p8(L->external_scanner.states[i]); }
  uint32_t rwc=0,rwm=0;
#if LANGUAGE_VERSION >= 15
  rwm=L->max_reserved_word_set_size; if(rwm){ for(uint32_t s=0;s<st;s++) if(L->lex_modes[s].reserved_word_set_id+1u>rwc)rwc=L->lex_modes[s].reserved_word_set_id+1; for(uint32_t i=0;i<rwc*rwm;i++)p16(L->reserved_words[i]); }
#endif
  uint32_t fl=0; if(L->primary_state_ids){fl=1; for(uint32_t s=0;s<st;s++)p16(L->primary_state_ids[s]);}
  uint32_t h[]={2,LANGUAGE_VERSION,sc,al,tc,etc,els,st,lst,L->field_count,pid,mas,ls,lr,lu,ks,kr,ku,L->keyword_capture_token,rwc,rwm,ac,ac,fme,stl,rle,fl};
  memcpy(o,"BSTB",4); for(int i=0;i<27;i++){ uint32_t v=h[i]; for(int k=0;k<4;k++)o[4+i*4+k]=v>>(8*k); }
  (void)hdr;
  fwrite(o,1,on,stdout); fprintf(stderr,"states %u syms %u lex %u/%u/%u ext %u/%u bytes %zu\n",st,sc,ls,lr,lu,etc,els,on);
  return 0;
}
