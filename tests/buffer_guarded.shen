\\ Typed loops over a check that tests/buffer_registers.shen declares before loading them.
\\ The way out at I = 2 shuts the door by a call and checks it again: that check stays.
(define buffer-guarded.walk {buffer-loop.door --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  D B I N Acc -> (if (fx>= I N)
                     Acc
                     (let E (buffer-loop.open-door D)
                       (if (fx= I 2)
                           (do (buffer-loop.shut E) (buffer-loop.open-door E) 100)
                           (buffer-guarded.walk D B (fx+ I 1) N (fx+ Acc (shen-jit.u8 B I)))))))

(define buffer-guarded.names {buffer-loop.tag --> buffer.storage --> fixnum --> fixnum --> fixnum --> fixnum}
  T B I N Acc -> (if (fx>= I N)
                     Acc
                     (let D (buffer-loop.named T)
                       (if (fx= I 2)
                           (do (buffer-loop.rename D) (if (= (buffer-loop.tag.name D) "new") 100 0))
                           (buffer-guarded.names T B (fx+ I 1) N
                                                 (fx+ Acc (fx+ (shen-jit.u8 B I) (if (= (buffer-loop.tag.name D) "old") 0 1))))))))
