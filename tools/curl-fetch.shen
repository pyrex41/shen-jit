\\ Bounded streaming download. Build the optional adapters with make curl fs first.

(shen.x.namespace curl-fetch
  (import result ok err)
  (use buffer)
  (use curl)
  (use fs)
  (use io)
  (shadow open)
  (externals [*argv* body-limit chunk-size download http timeout])

\\ The destination is a temporary sibling that replaces Path only once the transfer and its close
\\ have succeeded. The transfer closes Out, and the replacement's own close then returns that result.
(define open
  Out R ->
    (if (and (>= (curl.status R) 200) (< (curl.status R) 300))
        (:ok Out)
        (:err (io.native-error download http (curl.status R) (curl.url R) "download requires a 2xx response"))))

(define fetch
  URL Out ->
    (curl.with-client
      (/. Client
        (curl.request-with-sink Client "GET" URL [] (buffer.new 0) (/. Head (open Out Head))
          [[body-limit 1073741824] [chunk-size 16384] [timeout 30000]]))))

(define finished
  (:ok R) -> (output "Saved ~A bytes~%" (curl.body-length R))
  (:err Error) -> (error "download: ~A (~A; ~A bytes written)"
                    (io.error-message Error) (io.error-code Error) (io.error-progress Error)))

(define main
  [_ URL Path] -> (finished (fs.with-replacement Path (/. Out (fetch URL Out))))
  _ -> (error "usage: shen-jit script tools/curl-fetch.shenmod URL FILE"))

(main (value *argv*))

)
