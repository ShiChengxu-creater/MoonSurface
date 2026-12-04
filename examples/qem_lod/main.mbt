///|
fn main {
  try! ({
    // A closed octahedron. Use 180 degrees for this deliberately faceted input
    // so the demonstration has no detected creases to lock.
    let model = @surface.Model::new(
      @surface.Mesh::from_indexed(
        [
          { x: 1.0, y: 0.0, z: 0.0, },
          { x: 0.0, y: 1.0, z: 0.0, },
          { x: -1.0, y: 0.0, z: 0.0, },
          { x: 0.0, y: -1.0, z: 0.0, },
          { x: 0.0, y: 0.0, z: 1.0, },
          { x: 0.0, y: 0.0, z: -1.0, },
        ],
        [
          (4, 0, 1),
          (4, 1, 2),
          (4, 2, 3),
          (4, 3, 0),
          (5, 1, 0),
          (5, 2, 1),
          (5, 3, 2),
          (5, 0, 3),
        ],
      ),
      sharp_angle_degrees=180.0,
    )
    let { output, report, } = @surface.simplify_qem(model, 6)
    output.mesh.validate()
    guard report.stop is @surface.TargetReached else {
      abort("face cap not met")
    }
    println(
      "qem_lod: \{report.input_faces} -> \{report.output_faces} faces, chi=\{output.mesh.stats().euler}",
    )
  })
}
