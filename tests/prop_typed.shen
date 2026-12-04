\\ Typed client checks for lib/prop.shen and lib/prop/smt.shen.
\\ Loaded under (tc +) and (optimise +) with -m prop -m prop/smt.

(define prop-typed.run-basic
  {--> boolean}
  -> (let R (prop.check-seed "typed-range" 1 50 (prop.fixnum-range 0 10)
              (/. X (and (fx>= X 0) (fx<= X 10))))
       (and (prop.passed? R) (= (prop.trials R) 50))))

(define prop-typed.run-pair
  {--> boolean}
  -> (let G (prop.pair (prop.fixnum-range 1 5) (prop.bool))
          R (prop.check "typed-pair" 40 G (/. P (fx>= (fst P) 1)))
       (prop.passed? R)))

(define prop-typed.run-smt
  {--> boolean}
  -> (let G (prop.smt-gen [[<= 0 x] [<= x 10]] [x] 4)
          R (prop.check "typed-smt" 20 G (/. M (let V (prop.smt-value x M) (and (fx>= V 0) (fx<= V 10)))))
       (prop.passed? R)))

(define prop-typed.all
  {--> boolean}
  -> (and (prop-typed.run-basic) (prop-typed.run-pair) (prop-typed.run-smt)))
