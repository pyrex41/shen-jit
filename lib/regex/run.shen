\\ Typed, (optimise +)-compiled DFA execution loops over flat immutable shen-jit.bytes tables.
\\ Part of module regex (lib/regex.shenmod).

(shen.x.namespace regex
  (use shen-jit)
  (use buffer)
  (use bytes)

\\ Full-input anchored match using the full-match DFA (LeftmostFirst? = false).
(define dfa-match-loop
  {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum
   --> buffer.storage --> buffer.storage --> buffer.storage --> boolean}
  Input I End State NumClasses ClassMap Trans Accept ->
    (if (fx>= I End)
        (= (shen-jit.u8 Accept State) 1)
        (let Cls (shen-jit.u8 ClassMap (shen-jit.u8 Input I))
             Next (shen-jit.u16 Trans (fx* (fx+ (fx* State NumClasses) Cls) 2))
          (if (= Next 65535)
              false
              (dfa-match-loop Input (fx+ I 1) End Next NumClasses ClassMap Trans Accept)))))

(define dfa-match?
  {dfa-table --> buffer.storage --> fixnum --> fixnum --> boolean}
  Dfa Input Start End ->
    (dfa-match-loop Input Start End (dfa-table.start Dfa) (dfa-table.num-classes Dfa)
                    (dfa-table.class-map Dfa) (dfa-table.trans Dfa) (dfa-table.accept Dfa)))

\\ Call-free inner DFA loop for unanchored/anchored find (no calls inside so every value stays
\\ in registers). When StopAtZero is true and State returns to 0 with LastMatch = -1, returns
\\ (- -2 NextI) so the outer prefilter loop can skip ahead with bytes.find / bytes.span.
(define dfa-find-raw-loop
  {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum
   --> buffer.storage --> buffer.storage --> buffer.storage --> boolean --> fixnum}
  Input I End State LastMatch NumClasses ClassMap Trans Accept StopAtZero ->
    (if (fx>= I End)
        LastMatch
        (let Cls (shen-jit.u8 ClassMap (shen-jit.u8 Input I))
             Next (shen-jit.u16 Trans (fx* (fx+ (fx* State NumClasses) Cls) 2))
          (if (= Next 65535)
              LastMatch
              (let NextI (fx+ I 1)
                   NextLast (if (= (shen-jit.u8 Accept Next) 1) NextI LastMatch)
                (if (and StopAtZero (= Next 0) (= NextLast -1))
                    (fx- -2 NextI)
                    (dfa-find-raw-loop Input NextI End Next NextLast NumClasses
                                       ClassMap Trans Accept StopAtZero)))))))

\\ Outer prefilter loop: jumps to the next candidate byte/class with bytes.find or bytes.span,
\\ then delegates to the call-free register loop dfa-find-raw-loop.
(define dfa-find-prefilter-loop
  {buffer.storage --> fixnum --> fixnum --> fixnum
   --> buffer.storage --> buffer.storage --> buffer.storage
   --> fixnum --> fixnum --> string --> fixnum}
  Input I End NumClasses ClassMap Trans Accept PfKind PfByte PfClass ->
    (if (fx>= I End)
        -1
        (let Jump (if (= PfKind 1)
                      (bytes.find Input I End PfByte)
                      (bytes.span Input I End PfClass))
          (if (fx>= Jump End)
              -1
              (let Res (dfa-find-raw-loop Input Jump End 0 -1 NumClasses
                                          ClassMap Trans Accept true)
                (if (fx< Res -1)
                    (dfa-find-prefilter-loop Input (fx- -2 Res) End NumClasses
                                             ClassMap Trans Accept PfKind PfByte PfClass)
                    Res))))))

(define dfa-find-end
  {dfa-table --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum --> string --> fixnum}
  Dfa Input Start End PfKind PfByte PfClass ->
    (let Accept (dfa-table.accept Dfa)
         S0 (dfa-table.start Dfa)
         InitLast (if (= (shen-jit.u8 Accept S0) 1) Start -1)
      (if (and (= InitLast -1) (not (= PfKind 0)))
          (dfa-find-prefilter-loop Input Start End (dfa-table.num-classes Dfa)
                                   (dfa-table.class-map Dfa) (dfa-table.trans Dfa) Accept
                                   PfKind PfByte PfClass)
          (dfa-find-raw-loop Input Start End S0 InitLast (dfa-table.num-classes Dfa)
                             (dfa-table.class-map Dfa) (dfa-table.trans Dfa) Accept false))))

\\ Anchored-at-start leftmost-first DFA (no prefilter jump; returns MatchEnd or -1).
(define dfa-find-anchored
  {dfa-table --> buffer.storage --> fixnum --> fixnum --> fixnum}
  Dfa Input Start End ->
    (let Accept (dfa-table.accept Dfa)
         S0 (dfa-table.start Dfa)
         InitLast (if (= (shen-jit.u8 Accept S0) 1) Start -1)
      (dfa-find-raw-loop Input Start End S0 InitLast (dfa-table.num-classes Dfa)
                         (dfa-table.class-map Dfa) (dfa-table.trans Dfa) Accept false)))

\\ Reverse greedy DFA: runs backwards from MatchEnd down to SearchStart, returning leftmost MatchStart.
(define dfa-find-start-loop
  {buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum --> fixnum
   --> buffer.storage --> buffer.storage --> buffer.storage --> fixnum}
  Input I Limit State LastStart NumClasses ClassMap Trans Accept ->
    (if (fx<= I Limit)
        LastStart
        (let Prev (fx- I 1)
             Cls (shen-jit.u8 ClassMap (shen-jit.u8 Input Prev))
             Next (shen-jit.u16 Trans (fx* (fx+ (fx* State NumClasses) Cls) 2))
          (if (= Next 65535)
              LastStart
              (let NextLast (if (= (shen-jit.u8 Accept Next) 1) Prev LastStart)
                (dfa-find-start-loop Input Prev Limit Next NextLast NumClasses
                                     ClassMap Trans Accept))))))

(define dfa-find-start
  {dfa-table --> buffer.storage --> fixnum --> fixnum --> fixnum}
  Dfa Input SearchStart MatchEnd ->
    (let Accept (dfa-table.accept Dfa)
         S0 (dfa-table.start Dfa)
         InitLast (if (= (shen-jit.u8 Accept S0) 1) MatchEnd -1)
      (dfa-find-start-loop Input MatchEnd SearchStart S0 InitLast (dfa-table.num-classes Dfa)
                           (dfa-table.class-map Dfa) (dfa-table.trans Dfa) Accept)))

)
