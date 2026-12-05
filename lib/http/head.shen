\\ One bounded HTTP head through CRLFCRLF, over our own reader. Module http.
\\ This frames bytes; request-line/field semantics and body framing belong to a complete parser.
\\ deadline.shen is needed only by http.read-head-until.

(shen.x.namespace http
  (use result)
  (use buffer)
  (use bytes)
  (use io)
  (use option)
  (use shen-jit)
  (import struct defstruct)
  (export head-reader read-head read-head-until token-range? value-range? field-colon field-value)

\\ A field line's syntax, RFC 9110 5, which the request parser, the response encoder and curl share.
\\ Classes of bytes for bytes.span, made as the code is read: a token's, whitespace, and what a field
\\ value or a line of a head may hold, a tab and bytes but controls.
(define token-bytes -> (bytes.class [33 35 36 37 38 39 42 43 45 46 94 95 96 124 126 [48 57] [65 90] [97 122]]))
(define ows-bytes -> (bytes.class [9 32]))
(define value-bytes -> (bytes.class [9 [32 126] [128 255]]))

(define token-byte?
  B -> (or (and (>= B 48) (<= B 57)) (and (>= B 65) (<= B 90)) (and (>= B 97) (<= B 122))
           (element? B [33 35 36 37 38 39 42 43 45 46 94 95 96 124 126])))

(define text-byte?
  B -> (or (= B 9) (and (>= B 32) (not (= B 127)))))

(define token-range?
  B At End -> (= (bytes.span B At End (token-bytes)) End))

(define value-range?
  B At End -> (= (bytes.span B At End (value-bytes)) End))

(define trim-start
  B At End -> (bytes.span B At End (ows-bytes)))

(define trim-end
  B At End -> (bytes.span-back B At End (ows-bytes)))

\\ Where the name of the field line from At to End ends, at its colon: -1 if it has none, or the
\\ name is not a token, as whitespace before the colon is not.
(define field-colon
  B At End -> (let Colon (bytes.find B At End 58)
                (if (and (> Colon At) (< Colon End) (token-range? B At Colon)) Colon -1)))

\\ The value from At to End, without the whitespace around it.
(define field-value
  B At End -> (let Start (trim-start B At End)
                   Stop (trim-end B Start End)
                (shen-jit.bytes->string B Start (- Stop Start))))

\\ A head reader: its borrowed reader, byte limit, accumulator, used count, CRLF state, saved
\\ result and busy flag.
(define show-head
  F -> (make-string "#<head-reader ~A/~A bytes>" (head-reader.used F) (head-reader.limit F)))

(defstruct head-reader
  (printer show-head)
  (reader : io.reader)
  (limit : fixnum)
  (mutable storage : (option.t buffer.view))
  (mutable used : fixnum)
  (mutable crlf : fixnum)
  (mutable result : (option.t (result.t (io.error * (option.t buffer.view)))))
  (mutable busy : boolean))

(preclude [head-reader.%match])

(synonyms wait-result (result.t (io.error * result.empty)))

)
