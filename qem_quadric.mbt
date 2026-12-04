///|
/// Ten coefficients of a symmetric homogeneous quadric in Model coordinates.
priv struct Quadric {
  xx : Double
  xy : Double
  xz : Double
  yy : Double
  yz : Double
  zz : Double
  xw : Double
  yw : Double
  zw : Double
  ww : Double
}

///|
fn Quadric::plane(normal : Vec3, d : Double) -> Quadric {
  let { x, y, z, } = normal
  {
    xx: x * x,
    xy: x * y,
    xz: x * z,
    yy: y * y,
    yz: y * z,
    zz: z * z,
    xw: x * d,
    yw: y * d,
    zw: z * d,
    ww: d * d,
  }
}

///|
fn Quadric::add(self : Quadric, other : Quadric) -> Quadric {
  {
    xx: self.xx + other.xx,
    xy: self.xy + other.xy,
    xz: self.xz + other.xz,
    yy: self.yy + other.yy,
    yz: self.yz + other.yz,
    zz: self.zz + other.zz,
    xw: self.xw + other.xw,
    yw: self.yw + other.yw,
    zw: self.zw + other.zw,
    ww: self.ww + other.ww,
  }
}

///|
fn Quadric::cost(self : Quadric, point : Vec3) -> Double {
  let { x, y, z, } = point
  let value = x * (self.xx * x + 2.0 * (self.xy * y + self.xz * z + self.xw)) +
    y * (self.yy * y + 2.0 * (self.yz * z + self.yw)) +
    z * (self.zz * z + 2.0 * self.zw) +
    self.ww
  // The exact squared-plane cost is nonnegative. Cancellation can round below zero.
  if value < 0.0 && finite(value) {
    0.0
  } else {
    value
  }
}

///|
/// Solve the symmetric 3x3 normal equations after scaling. A nearly singular
/// system leaves candidate selection to the edge midpoint and endpoints.
fn Quadric::minimum(self : Quadric) -> Vec3? {
  let scale = Double::max(self.xx, Double::max(self.yy, self.zz))
  if scale <= 0.0 || !finite(scale) {
    return None
  }
  let xx = self.xx / scale
  let xy = self.xy / scale
  let xz = self.xz / scale
  let yy = self.yy / scale
  let yz = self.yz / scale
  let zz = self.zz / scale
  let adj_xx = yy * zz - yz * yz
  let adj_xy = xz * yz - xy * zz
  let adj_xz = xy * yz - xz * yy
  let adj_yy = xx * zz - xz * xz
  let adj_yz = xy * xz - xx * yz
  let adj_zz = xx * yy - xy * xy
  let det = xx * adj_xx + xy * adj_xy + xz * adj_xz
  if det <= 1.0e-12 || !finite(det) {
    return None
  }
  let bx = -self.xw / scale
  let by = -self.yw / scale
  let bz = -self.zw / scale
  let x = (adj_xx * bx + adj_xy * by + adj_xz * bz) / det
  let y = (adj_xy * bx + adj_yy * by + adj_yz * bz) / det
  let z = (adj_xz * bx + adj_yz * by + adj_zz * bz) / det
  if finite(x) && finite(y) && finite(z) {
    Some({ x, y, z, })
  } else {
    None
  }
}
