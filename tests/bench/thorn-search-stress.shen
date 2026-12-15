(thorn.defaults)
(set thorn.*depth* 13)
(kb-> [[all x [[~ [r d a]] <=> [[~ [q a]] <=> [~ [p x]]]]]
       [all x [all y [[[r [g x] [h [h y y] y]] <=> [p [g a]]] v [[q [g [g x]]] & [q y]]]]]])
(<-kb [all x [all y [r x d]]])
(<-kb [~ [exists x [exists y [p d]]]])
(<-kb [[p b] & [[[q [h a b]] <=> [p [h [g a] [h d b]]]] => [p b]]])
(<-kb [all x [all y [~ [exists z [q [h [h a b] a]]]]]])
