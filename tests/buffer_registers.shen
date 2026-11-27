\\ Run sealed under (optimise +): a typed loop over a view reads its bytes in registers, as the
\\ buffer's checks and accessors are typed (lib/buffer-typed.shen) and inline into it, and they
\\ still check the view and the index as before.
(set buffer-registers.passed 0)
(set buffer-registers.failed 0)

(define buffer-registers.check
  Name Expected Actual
  -> (if (= Expected Actual)
         (set buffer-registers.passed (+ 1 (value buffer-registers.passed)))
         (do (set buffer-registers.failed (+ 1 (value buffer-registers.failed)))
             (output "FAIL ~A: wanted ~S, got ~S~%" Name Expected Actual))))

(define buffer-registers.instructions
  F -> (let Code (hd (tl (tl (shen-jit.code F)))) (hd (tl (tl (tl (tl (tl Code))))))))

(define buffer-registers.has?
  _ [] -> false
  Op [[Op | _] | _] -> true
  Op [_ | Is] -> (buffer-registers.has? Op Is))

(define buffer-registers.calls?
  _ [] -> false
  F [[call-sealed _ _ F | _] | _] -> true
  F [_ | Is] -> (buffer-registers.calls? F Is))

(define buffer-registers.error
  F -> (trap-error (do (thaw F) none) (/. E (error-to-string E))))

\\ The instructions after a loop's head, and whether some inlines F.
(define buffer-registers.in-loop
  [] -> []
  [[loop _] | Is] -> Is
  [_ | Is] -> (buffer-registers.in-loop Is))

(define buffer-registers.inlines?
  _ [] -> false
  F [[inline F | _] | _] -> true
  F [_ | Is] -> (buffer-registers.inlines? F Is))

(tc +)
(load "tests/buffer_loop.shen")
(tc -)

(let Is (buffer-registers.instructions buffer-loop.sum)
  (buffer-registers.check "a byte read in registers, with nothing called" [true false false]
    [(buffer-registers.has? word-load8 Is) (buffer-registers.calls? buffer.u8 Is)
     (buffer-registers.calls? buffer.check Is)]))
(let V (buffer.from-string "abc")
  (do (buffer-registers.check "the sum" 294 (buffer-loop.sum V 0 (buffer.length V) 0))
      (buffer-registers.check "past the end" "buffer: range 3 + 1 exceeds 3 bytes"
        (buffer-registers.error (freeze (buffer-loop.sum V 0 4 0))))
      (buffer-registers.check "a slice" 197 (let S (buffer.slice V 1 2) (buffer-loop.sum S 0 2 0)))
      (buffer-registers.check "a negative index" "buffer: -1 is not a nonnegative index"
        (buffer-registers.error (freeze (buffer.u8 V -1))))))

\\ The view's check runs once, before the loop, and only if the loop goes round: a view that is not
\\ whole raises as it did in the first round, and goes unchecked where no round reads it.
(let Is (buffer-registers.instructions buffer-loop.sum)
  (buffer-registers.check "the view checked before the loop, not in it" [true false]
    [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))]))
(let Short (buffer.make (shen-jit.bytes 2) 0 3)
  (do (buffer-registers.check "a view longer than its storage" "buffer: backing storage is shorter than the view"
        (buffer-registers.error (freeze (buffer-loop.sum Short 0 3 0))))
      (buffer-registers.check "not a view" "buffer: 42 is not a view"
        (buffer-registers.error (freeze (buffer-loop.sum 42 0 3 0))))
      (buffer-registers.check "no round, no check" 7 (buffer-loop.sum Short 3 3 7))))
(let W (buffer.new 3)
     Is (buffer-registers.instructions buffer-loop.marked)
  (do (buffer-registers.check "a check after a write stays in the loop" [true true]
        [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))])
      (buffer-registers.check "and raises after it" "buffer: backing storage is shorter than the view"
        (buffer-registers.error (freeze (buffer-loop.marked W (buffer.make (shen-jit.bytes 1) 0 3) 0 3 0))))
      (buffer-registers.check "the write made first" 1 (buffer.u8 W 0))
      (buffer-registers.check "both read and written" 294
        (buffer-loop.marked W (buffer.from-string "abc") 0 3 0))))
(let V (buffer.new 4)
     Is (buffer-registers.instructions buffer-loop.fill)
  (do (buffer-registers.check "a check before a write, out of the loop" [true false]
        [(buffer-registers.inlines? buffer.check Is) (buffer-registers.inlines? buffer.check (buffer-registers.in-loop Is))])
      (buffer-registers.check "written" [4 7 7] [(buffer-loop.fill V 0 4 7) (buffer.u8 V 0) (buffer.u8 V 3)])
      (buffer-registers.check "past the end, after the writes before it" ["buffer: range 4 + 1 exceeds 4 bytes" 9]
        [(buffer-registers.error (freeze (buffer-loop.fill V 2 5 9))) (buffer.u8 V 3)])))

(output "~A passed, ~A failed~%" (value buffer-registers.passed) (value buffer-registers.failed))
