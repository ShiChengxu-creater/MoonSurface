///|
test "quadric cost and minimum agree with three independent planes" {
  let quadric = Quadric::plane({ x: 1.0, y: 0.0, z: 0.0, }, -1.0)
    .add(Quadric::plane({ x: 0.6, y: 0.8, z: 0.0, }, -2.2))
    .add(Quadric::plane({ x: 0.0, y: 0.6, z: 0.8, }, -3.6))
  let minimum = quadric.minimum().unwrap()
  assert_true(v_length(v_sub(minimum, { x: 1.0, y: 2.0, z: 3.0, })) < 1.0e-12)
  assert_true(quadric.cost(minimum) < 1.0e-12)
  let at_origin = quadric.cost({ x: 0.0, y: 0.0, z: 0.0, })
  assert_true((at_origin - (1.0 + 2.2 * 2.2 + 3.6 * 3.6)).abs() < 1.0e-12)
}

///|
test "rank deficient plane quadric leaves the placement to edge samples" {
  let plane = Quadric::plane({ x: 0.0, y: 0.0, z: 1.0, }, -0.25)
  assert_true(plane.add(plane).minimum() is None)
  assert_eq(plane.cost({ x: 0.5, y: 0.25, z: 0.75, }), 0.25)
}
