(thorn.defaults)
(set thorn.*depth* 13)
(kb-> [[all x [all y [[[p [e x y]] & [p x]] => [p y]]]]
       [all x [all y [[[p x] & [p y]] => [p [n d]]]]]
       [all y [p [n y]]]
       [all x [[[p [n x]] & [p b]] => [p a]]]
       [all z [all x [[[p z] & [[p z] & [p [e b [e x b]]]]] => [p b]]]]])
(<-kb [p b])
