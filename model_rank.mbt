///|
/// Bounds refer to the stacked Jacobian of the expressions referenced by the
/// request. They never assert existence, feasibility, or root uniqueness.
pub(all) struct InspectionRank {
  columns : Int32
  active_rows : Int32
  available_rows : Int32
  verified_lower : Int32
  structural_upper : Int32
  pivot_columns : Array[Int32]
}

///|
fn match_inspection_row(
  row : Int32,
  structure : Array[Array[Bool]],
  seen : Array[Bool],
  matched : Array[Int32],
) -> Bool {
  for column in 0..<matched.length() {
    if !structure[row][column] || seen[column] {
      continue
    }
    seen[column] = true
    let other = matched[column]
    if other < 0 || match_inspection_row(other, structure, seen, matched) {
      matched[column] = row
      return true
    }
  }
  false
}

///|
// A nonzero k-by-k minor needs a permutation of k structurally possible
// nonzero entries. Maximum bipartite matching therefore bounds rank above.
fn inspection_structural_rank(
  structure : Array[Array[Bool]],
  columns : Int32,
) -> Int32 {
  let matched = Array::make(columns, -1)
  let mut upper = 0
  for row in 0..<structure.length() {
    if match_inspection_row(
        row,
        structure,
        Array::make(columns, false),
        matched,
      ) {
      upper = upper + 1
      if upper == columns {
        break
      }
    }
  }
  upper
}

///|
fn inspection_interval_pivot(
  matrix : Array[Array[Interval]],
  first : Int32,
  column : Int32,
) -> Int32? {
  let mut selected = None
  let mut strongest = 0.0
  for row in first..<matrix.length() {
    let pivot = matrix[row][column]
    if !pivot.finite() || pivot.contains(0.0) {
      continue
    }
    let strength = pivot.lo.abs().min(pivot.hi.abs())
    if strength > strongest {
      selected = Some(row)
      strongest = strength
    }
  }
  selected
}

///|
// Each accepted pivot interval excludes zero for every matrix pointwise
// enclosed by rows. Row operations are enclosed by interval arithmetic.
fn inspection_verified_pivots(
  rows : Array[Array[Interval]],
  columns : Int32,
  upper : Int32,
) -> Array[Int32] {
  let matrix = rows.map(row => row.map(value => value))
  let pivots : Array[Int32] = []
  for column in 0..<columns {
    let first = pivots.length()
    if first == upper || first == matrix.length() {
      break
    }
    let pivot_row = match inspection_interval_pivot(matrix, first, column) {
      None => continue
      Some(row) => row
    }
    let chosen = matrix[pivot_row]
    matrix[pivot_row] = matrix[first]
    matrix[first] = chosen
    let pivot = chosen[column]
    for row in (first + 1)..<matrix.length() {
      let current = matrix[row]
      let multiplier = current[column].div(pivot)
      for j in (column + 1)..<columns {
        current[j] = current[j].sub(multiplier.mul(chosen[j]))
      }
    }
    pivots.push(column)
  }
  pivots
}

///|
fn inspect_rank(
  atoms : Array[InspectionAtom],
  columns : Int32,
) -> InspectionRank {
  let structure : Array[Array[Bool]] = []
  let rows : Array[Array[Interval]] = []
  for atom in atoms {
    if !atom.active {
      continue
    }
    structure.push(atom.dependencies)
    if atom.gradient is Some(gradient) {
      rows.push(gradient)
    }
  }
  let structural_upper = inspection_structural_rank(structure, columns)
  let pivot_columns = inspection_verified_pivots(
    rows, columns, structural_upper,
  )
  {
    columns,
    active_rows: structure.length(),
    available_rows: rows.length(),
    verified_lower: pivot_columns.length(),
    structural_upper,
    pivot_columns,
  }
}

///|
fn inspect_rank_json(rank : InspectionRank, names : Array[String]) -> Json {
  let status = if rank.structural_upper < rank.columns {
    "structurally_column_deficient"
  } else if rank.available_rows == rank.active_rows &&
    rank.verified_lower == rank.columns {
    "full_column_rank"
  } else {
    "unknown"
  }
  {
    "scope": "active_expression_stack",
    "status": Json::string(status),
    "columns": Json::number(rank.columns.to_double()),
    "active_rows": Json::number(rank.active_rows.to_double()),
    "available_rows": Json::number(rank.available_rows.to_double()),
    "verified_lower": Json::number(rank.verified_lower.to_double()),
    "structural_upper": Json::number(rank.structural_upper.to_double()),
    "pivot_variables": Json::array(
      rank.pivot_columns.map(column => Json::string(names[column])),
    ),
  }
}
