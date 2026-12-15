(define thorn.compile.cli
  ["--cache" | Args] Closed false -> (thorn.compile.cli Args Closed true)
  ["--closed" | Args] false Cache -> (thorn.compile.cli Args true Cache)
  [Source Target] Closed Cache ->
    (do (if Cache (thorn.memo.configure auto auto auto) skip)
        (thorn.program.build Source Target Closed))
    where (and (not (element? Source ["--cache" "--closed"]))
               (not (element? Target ["--cache" "--closed"])))
  _ _ _ -> (error "usage: shen-jit-thorn script tools/thorn-compile.shen [--cache] [--closed] SOURCE EXECUTABLE"))

(thorn.compile.cli (tl (value *argv*)) false false)
