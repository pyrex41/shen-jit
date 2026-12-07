\\ Monotonic milliseconds over the FFI. Module clock.
\\ POSIX timespec uses two 64-bit fields on the supported platforms. Windows gives the performance
\\ counter's count and its frequency, each a 64-bit integer.

(shen.x.namespace clock
  (use buffer)
  (use deadline)
  (use shen-jit)
  (externals [bytes deadline define-foreign int32])
  (export clock.deadline => deadline monotonic)

(shen-jit.library lib ["libc.so.6" "libSystem.dylib"])
(shen-jit.library win ["kernel32.dll"])

(define-foreign c-monotonic lib "clock_gettime" (int32 bytes) --> int32)
(define-foreign c-counter win "QueryPerformanceCounter" (bytes) --> int32)
(define-foreign c-frequency win "QueryPerformanceFrequency" (bytes) --> int32)

\\ The FFI does not derive signatures for byte-buffer arguments.
(declare c-monotonic [number --> [buffer.storage --> number]])
(declare c-counter [buffer.storage --> number])
(declare c-frequency [buffer.storage --> number])

)
