\\ A typed loop over a view, which tests/buffer_registers.shen loads under (tc +).
(define buffer-loop.sum {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Acc -> (if (fx>= I N) Acc (buffer-loop.sum V (fx+ I 1) N (fx+ Acc (buffer.u8 V I)))))

\\ A loop that writes into W before it reads V each round: W's check goes before the loop, as nothing
\\ comes before it, and V's stays in the loop, after the write.
(define buffer-loop.marked {buffer.view --> buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  W V I N Acc -> (if (fx>= I N)
                     Acc
                     (let Marked (buffer.u8-> W I 1)
                       (buffer-loop.marked W V (fx+ I 1) N (fx+ Acc (buffer.u8 V I))))))

\\ A loop that writes into the view it passes on, each round: the check goes before the loop.
(define buffer-loop.fill {buffer.view --> fixnum --> fixnum --> fixnum --> fixnum}
  V I N Byte -> (if (fx>= I N) I (do (buffer.u8-> V I Byte) (buffer-loop.fill V (fx+ I 1) N Byte))))
