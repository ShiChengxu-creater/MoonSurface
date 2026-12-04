///|
pub(all) enum SimplifyStop {
  TargetReached
  NoLegalCandidate
  AttemptBudget
} derive(Eq, Debug)

///|
pub extend SimplifyStop with Eq::{equal, not_equal}

///|
pub extend SimplifyStop with @debug.Debug::{to_repr}

///|
pub(all) struct SimplifyReport {
  input_faces : Int
  target_faces : Int
  output_faces : Int
  attempts : Int
  collapses : Int
  rejected_topology : Int
  rejected_geometry : Int
  rejected_attributes : Int
  max_quadric_cost : Double
  stop : SimplifyStop
}

///|
pub(all) struct SimplifyResult {
  output : ModelSnapshot
  report : SimplifyReport
}

///|
priv struct QemPlacement {
  point : Vec3
  fraction : Double
  cost : Double
  order : Int
} derive(Eq)

///|
priv struct QemCandidate {
  edge : (Int, Int)
  placement : QemPlacement
  revision : Int
  rank : Int
} derive(Eq)

///|
// The standard heap pops the largest value. Reverse cost and id comparisons.
impl Compare for QemCandidate with fn compare(self, other) {
  let cost_order = other.placement.cost.compare(self.placement.cost)
  if cost_order != 0 {
    return cost_order
  }
  let first_order = other.edge.0.compare(self.edge.0)
  if first_order != 0 {
    return first_order
  }
  let second_order = other.edge.1.compare(self.edge.1)
  if second_order != 0 {
    return second_order
  }
  let revision_order = self.revision.compare(other.revision)
  if revision_order != 0 {
    return revision_order
  }
  other.rank.compare(self.rank)
}

///|
priv struct QemFrontier {
  heap : @priority_queue.PriorityQueue[QemCandidate]
  pending : Map[(Int, Int), QemCandidate]
}

///|
fn QemFrontier::put(self : QemFrontier, candidate : QemCandidate) -> Unit {
  self.pending[candidate.edge] = candidate
  self.heap.push(candidate)
}

///|
fn QemFrontier::pop(self : QemFrontier) -> QemCandidate? {
  while self.heap.pop() is Some(candidate) {
    if self.pending.get(candidate.edge) is Some(current) &&
      current.revision == candidate.revision &&
      current.rank == candidate.rank {
      self.pending.remove(candidate.edge)
      return Some(candidate)
    }
  }
  None
}

///|
fn QemFrontier::trim(self : QemFrontier) -> Unit {
  // Rebuild only the heap when stale entries accumulate. Keep pending fallback
  // ranks so rejected placements do not reappear until their one-ring changes.
  if self.heap.length() > 2 * self.pending.length() + 64 {
    self.heap.clear()
    for _, candidate in self.pending {
      self.heap.push(candidate)
    }
  }
}

///|
fn qem_quadrics(state : ModelState) -> Array[Quadric] {
  let quadrics = Array::make(
    state.points.length(),
    Quadric::plane({ x: 0.0, y: 0.0, z: 0.0, }, 0.0),
  )
  for face in state.faces {
    if face.alive {
      let normal = state.face_normal(face)
      let plane = Quadric::plane(normal, -v_dot(normal, state.points[face.a]))
      for v in [face.a, face.b, face.c] {
        quadrics[v] = quadrics[v].add(plane)
      }
    }
  }
  quadrics
}

///|
fn qem_candidate(
  state : ModelState,
  quadrics : Array[Quadric],
  edge : (Int, Int),
  revision : Int,
  rank : Int,
) -> QemCandidate? {
  let a = state.points[edge.0]
  let b = state.points[edge.1]
  let quadric = quadrics[edge.0].add(quadrics[edge.1])
  let midpoint = v_lerp(a, b, 0.5)
  let direction = v_sub(b, a)
  let length_sq = v_dot(direction, direction)
  let options : Array[(Vec3, Double)] = []
  if quadric.minimum() is Some(point) && length_sq > 0.0 {
    let delta = v_sub(point, midpoint)
    // Keep a solved position near its edge and within a finite normalized range.
    if v_dot(delta, delta) <= length_sq &&
      abs(point.x) <= 2.0 &&
      abs(point.y) <= 2.0 &&
      abs(point.z) <= 2.0 {
      let fraction = v_dot(v_sub(point, a), direction) / length_sq
      options.push((point, Double::max(0.0, Double::min(1.0, fraction))))
    }
  }
  options.push((midpoint, 0.5))
  options.push((a, 0.0))
  options.push((b, 1.0))
  let placements : Array[QemPlacement] = []
  for order, (point, fraction) in options {
    let cost = quadric.cost(point)
    if finite(cost) && !placements.iter().any(fn(p) { p.point == point }) {
      placements.push({ point, fraction, cost, order, })
    }
  }
  placements.sort_by(fn(a, b) {
    if a.cost == b.cost {
      a.order.compare(b.order)
    } else {
      a.cost.compare(b.cost)
    }
  })
  if rank < placements.length() {
    Some({ edge, placement: placements[rank], revision, rank, })
  } else {
    None
  }
}

///|
fn qem_refresh(
  frontier : QemFrontier,
  state : ModelState,
  quadrics : Array[Quadric],
  pinned : Array[Bool],
  keep : Int,
  remove : Int,
  retired_neighbors : Array[Int],
  revision : Int,
) -> Unit {
  let affected : Map[Int, Bool] = Map([(keep, true)])
  for v in retired_neighbors {
    frontier.pending.remove(edge_key(remove, v))
    affected[v] = true
  }
  for v in state.neighbors(keep) {
    affected[v] = true
  }
  // Revisit every viable edge incident on a changed face, including edges
  // whose earlier rejection may no longer apply after this collapse.
  for v, _ in affected {
    if pinned[v] {
      continue
    }
    for neighbor in state.neighbors(v) {
      if pinned[neighbor] || (neighbor < v && affected.contains(neighbor)) {
        continue
      }
      let edge = edge_key(v, neighbor)
      if qem_candidate(state, quadrics, edge, revision, 0) is Some(candidate) {
        frontier.put(candidate)
      } else {
        frontier.pending.remove(edge)
      }
    }
  }
  frontier.trim()
}

///|
/// Simplify to at most target_faces using accumulated squared plane error.
/// Each accepted interior collapse removes two faces. Feature vertices stay fixed.
/// The input is unchanged. The result owns its data and counts attempted placements.
pub fn simplify_qem(
  model : Model,
  target_faces : Int,
  max_attempts? : Int = 100_000,
) -> SimplifyResult raise SurfaceError {
  if target_faces < 0 ||
    target_faces > 1_000_000 ||
    max_attempts < 0 ||
    max_attempts > 200_000 {
    raise InvalidArgument("invalid QEM target or attempt budget")
  }
  let input_faces = model.face_count()
  let initial_report : SimplifyReport = {
    input_faces,
    target_faces,
    output_faces: input_faces,
    attempts: 0,
    collapses: 0,
    rejected_topology: 0,
    rejected_geometry: 0,
    rejected_attributes: 0,
    max_quadric_cost: 0.0,
    stop: if input_faces <= target_faces {
      TargetReached
    } else {
      AttemptBudget
    },
  }
  if input_faces <= target_faces || max_attempts == 0 {
    return { output: model.compact(), report: initial_report, }
  }
  let working = model.copy()
  let state = working.state
  let quadrics = qem_quadrics(state)
  let pinned = Array::make(state.points.length(), false)
  for edge, _ in state.constraints {
    pinned[edge.0] = true
    pinned[edge.1] = true
  }
  let frontier = QemFrontier::{
    heap: @priority_queue.from_array([]),
    pending: Map([]),
  }
  for (a, b) in state.edge_list() {
    if !pinned[a] &&
      !pinned[b] &&
      qem_candidate(state, quadrics, (a, b), 0, 0) is Some(candidate) {
      frontier.put(candidate)
    }
  }
  let mut attempts = 0
  let mut collapses = 0
  let mut rejected_topology = 0
  let mut rejected_geometry = 0
  let mut rejected_attributes = 0
  let mut max_quadric_cost = 0.0
  while state.nf > target_faces &&
        attempts < max_attempts &&
        frontier.pop() is Some(candidate) {
    let (keep, remove) = candidate.edge
    let retired_neighbors = state.neighbors(remove)
    attempts += 1
    try
      state.collapse(
        keep,
        remove,
        candidate.placement.fraction,
        1.7976931348623157e308,
        placement=Some(candidate.placement.point),
      )
    catch {
      NumericalFailure(_) | AttributeConflict(_) as error => {
        if error is AttributeConflict(_) {
          rejected_attributes += 1
        } else {
          rejected_geometry += 1
        }
        if qem_candidate(
            state,
            quadrics,
            candidate.edge,
            candidate.revision,
            candidate.rank + 1,
          )
          is Some(next) {
          frontier.put(next)
        }
      }
      ProtectedFeature(_, _) | CollapseTopology(_, _) => rejected_topology += 1
      error => raise error
    } noraise {
      _ => {
        collapses += 1
        max_quadric_cost = Double::max(
          max_quadric_cost,
          candidate.placement.cost,
        )
        quadrics[keep] = quadrics[keep].add(quadrics[remove])
        if state.nf > target_faces {
          qem_refresh(
            frontier, state, quadrics, pinned, keep, remove, retired_neighbors, collapses,
          )
        }
      }
    }
  }
  let stop = if state.nf <= target_faces {
    TargetReached
  } else if frontier.pending.is_empty() {
    NoLegalCandidate
  } else {
    AttemptBudget
  }
  {
    output: working.compact(),
    report: {
      ..initial_report,
      output_faces: state.nf,
      attempts,
      collapses,
      rejected_topology,
      rejected_geometry,
      rejected_attributes,
      max_quadric_cost,
      stop,
    },
  }
}
