///|
fn qem_grid() -> @moonsurface.Model raise @moonsurface.SurfaceError {
  let points : Array[@moonsurface.Vec3] = Array::makei(25, fn(v) {
    { x: (v % 5).to_double(), y: (v / 5).to_double(), z: 0.0, }
  })
  let faces = []
  for y in 0..<4 {
    for x in 0..<4 {
      let v = 5 * y + x
      faces.push((v, v + 1, v + 6))
      faces.push((v, v + 6, v + 5))
    }
  }
  let uv : Array[@moonsurface.Vec2] = points.map(fn(p) { { x: p.x, y: p.y, } })
  let corners : Array[@moonsurface.CornerUV] = faces.map(fn(f) {
    { a: uv[f.0], b: uv[f.1], c: uv[f.2], }
  })
  @moonsurface.Model::new(
    @moonsurface.Mesh::from_indexed(points, faces),
    attributes=[
      @moonsurface.VertexAttribute::new(
        "xy",
        2,
        @moonsurface.Linear,
        points.map(fn(p) { [p.x, p.y] }),
      ),
    ],
    corner_uvs=corners,
  )
}

///|
test "QEM retries the endpoints when midpoint unit vectors cancel" {
  let points : Array[@moonsurface.Vec3] = Array::makei(12, fn(v) {
    { x: (v % 4).to_double(), y: (v / 4).to_double(), z: 0.0, }
  })
  let faces = []
  for y in 0..<2 {
    for x in 0..<3 {
      let v = 4 * y + x
      faces.push((v, v + 1, v + 5))
      faces.push((v, v + 5, v + 4))
    }
  }
  let attr = @moonsurface.VertexAttribute::new(
    "normal",
    3,
    @moonsurface.UnitVector,
    Array::makei(12, fn(v) { [0.0, 0.0, if v == 6 { -1.0 } else { 1.0 }] }),
  )
  let model = @moonsurface.Model::new(
    @moonsurface.Mesh::from_indexed(points, faces),
    attributes=[attr],
  )
  let result = @moonsurface.simplify_qem(model, 10)
  assert_eq(result.report.stop, @moonsurface.TargetReached)
  assert_eq(result.report.rejected_attributes, 1)
  assert_eq(result.report.attempts, 2)
  assert_eq(result.output.attributes[0].values()[result.output.vertex_map[5]], [
    0.0, 0.0, 1.0,
  ])
}

///|
test "QEM reaches an odd face cap, preserves the planar boundary and transfers data" {
  let model = qem_grid()
  let original = model.compact()
  let result = @moonsurface.simplify_qem(model, 25)
  let output = result.output
  let report = result.report
  output.mesh.validate()
  assert_eq(report.stop, @moonsurface.TargetReached)
  assert_eq(
    (report.input_faces, report.target_faces, report.output_faces),
    (32, 25, 24),
  )
  assert_eq(report.collapses, 4)
  assert_eq(report.max_quadric_cost, 0.0)
  assert_eq(output.mesh.stats().boundary_edges, 16)
  assert_eq(output.mesh.stats().boundary_loops, 1)
  assert_eq(output.mesh.stats().euler, 1)
  for v in 0..<25 {
    let x = v % 5
    let y = v / 5
    if x == 0 || x == 4 || y == 0 || y == 4 {
      assert_true(output.vertex_map[v] >= 0)
      assert_eq(
        output.mesh.position(output.vertex_map[v]),
        original.mesh.position(v),
      )
    }
  }
  for v, row in output.attributes[0].values() {
    let point = output.mesh.position(v)
    assert_eq(row, [point.x, point.y])
  }
  for i, face in output.mesh.to_indexed().faces() {
    let corners = output.corner_uvs[i]
    for
      (v, uv) in [(face.0, corners.a), (face.1, corners.b), (face.2, corners.c)] {
      let p = output.mesh.position(v)
      assert_eq((uv.x, uv.y), (p.x, p.y))
    }
  }
  assert_eq(model.compact().mesh.to_indexed(), original.mesh.to_indexed())
}

///|
test "QEM distinguishes a protected floor, a satisfied cap and an attempt budget" {
  let triangle = @moonsurface.Model::new(
    @moonsurface.Mesh::from_indexed(
      [
        { x: 0.0, y: 0.0, z: 0.0, },
        { x: 1.0, y: 0.0, z: 0.0, },
        { x: 0.0, y: 1.0, z: 0.0, },
      ],
      [(0, 1, 2)],
    ),
  )
  let blocked = @moonsurface.simplify_qem(triangle, 0)
  assert_eq(blocked.report.stop, @moonsurface.NoLegalCandidate)
  assert_eq(blocked.report.attempts, 0)
  assert_eq(
    blocked.output.mesh.to_indexed(),
    triangle.compact().mesh.to_indexed(),
  )
  let satisfied = @moonsurface.simplify_qem(triangle, 1, max_attempts=0)
  assert_eq(satisfied.report.stop, @moonsurface.TargetReached)
  let partial = @moonsurface.simplify_qem(qem_grid(), 20, max_attempts=1)
  assert_eq(partial.report.stop, @moonsurface.AttemptBudget)
  assert_eq((partial.report.attempts, partial.report.output_faces), (1, 30))
}

///|
test "QEM rejects a topology-changing contraction on a closed tetrahedron" {
  let model = @moonsurface.Model::new(
    @moonsurface.Mesh::from_indexed(
      [
        { x: 0.0, y: 0.0, z: 0.0, },
        { x: 1.0, y: 0.0, z: 0.0, },
        { x: 0.0, y: 1.0, z: 0.0, },
        { x: 0.0, y: 0.0, z: 1.0, },
      ],
      [(0, 2, 1), (0, 1, 3), (1, 2, 3), (2, 0, 3)],
    ),
    sharp_angle_degrees=180.0,
  )
  let result = @moonsurface.simplify_qem(model, 2)
  assert_eq(result.report.stop, @moonsurface.NoLegalCandidate)
  assert_eq(result.report.rejected_topology, 6)
  assert_eq(result.output.mesh.to_indexed(), model.compact().mesh.to_indexed())
}
