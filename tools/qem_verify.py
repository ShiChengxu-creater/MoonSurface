"""Check target-driven jobs, feature preservation and sampled QEM geometry."""
from hashlib import sha256
import json
from pathlib import Path
import subprocess
import tempfile

from common import ROOT, evidence_base, run
from model_verify import np
from geometry_checks import constraints, metrics, surface_distance
from reference import audit, key


def folded_grid():
    """Distinct fold, UV seam, material seam, discrete interface and tagged edge."""
    width, height = 11, 9
    points = [[x, y, abs(x - 5)] for y in range(height) for x in range(width)]
    faces = []
    for y in range(height - 1):
        for x in range(width - 1):
            v = y * width + x
            faces.extend([[v, v + 1, v + width + 1], [v, v + width + 1, v + width]])
    uvs = [
        [[points[v][0] + (10 if min(p % width for p in face) >= 2 else 0), points[v][1]]
         for v in face]
        for face in faces
    ]
    return dict(
        format='moonsurface-model/1', positions=points, triangles=faces, corner_uvs=uvs,
        materials=[7 if min(v % width for v in face) >= 8 else 3 for face in faces],
        feature_edges=[[11 + 3, 22 + 3]],
        attributes=[
            dict(name='position_probe', width=3, interpolation='linear', values=points),
            dict(name='normal', width=3, interpolation='unit', values=[[0, 0, 1]] * len(points)),
            dict(name='label', width=1, interpolation='discrete',
                 values=[[int(y >= 5)] for _, y, _ in points]),
        ],
    )


def check_result(job, output):
    assert output['ok'] and output['format'] == 'moonsurface-model-result/1'
    source_faces, final_faces = job['triangles'], output['triangles']
    before = metrics(job['positions'], source_faces)
    after = metrics(output['positions'], final_faces)
    for name in ['euler', 'components', 'boundary_edges', 'boundary_loops']:
        assert before[name] == after[name], name

    report, = output['operations']
    operation, = job['operations']
    assert report['kind'] == operation['kind'] == 'simplify_qem'
    assert report['target_faces'] == operation['target_faces']
    assert report['input_faces'] == before['faces'] and report['output_faces'] == after['faces']
    assert before['faces'] - after['faces'] == 2 * report['collapses']
    assert before['vertices'] - after['vertices'] == report['collapses']
    assert report['attempts'] == sum(report[name] for name in (
        'collapses', 'rejected_topology', 'rejected_geometry', 'rejected_attributes'))
    assert report['attempts'] <= operation.get('max_attempts', 100_000)
    assert np.isfinite(report['max_quadric_cost']) and report['max_quadric_cost'] >= 0

    for mapping, total, survivors in [
        ('vertex_map', before['vertices'], after['vertices']),
        ('face_map', before['faces'], after['faces']),
    ]:
        ids = report[mapping]
        assert ids == output[mapping] and len(ids) == total
        assert sorted(i for i in ids if i != -1) == list(range(survivors))
    vertex_map = report['vertex_map']
    face_map = report['face_map']

    protected, _ = constraints(job)
    final_features = {tuple(sorted(edge)) for edge in output['feature_edges']}
    protected_vertices = sorted({v for edge in protected for v in edge})
    assert all(vertex_map[v] >= 0 for v in protected_vertices)
    assert {key(vertex_map[a], vertex_map[b]) for a, b in protected} == final_features
    p = np.asarray(job['positions'], dtype=float)
    q = np.asarray(output['positions'], dtype=float)
    diagonal = np.linalg.norm(np.ptp(p, axis=0))
    anchors = np.array(protected_vertices, dtype=int)
    drift = float(np.linalg.norm(q[np.asarray(vertex_map)[anchors]] - p[anchors], axis=1)
                  .max(initial=0))
    assert drift <= diagonal * 1e-9

    assert len(output['materials']) == len(final_faces)
    original_materials = job.get('materials') or [0] * len(source_faces)
    input_uvs = job.get('corner_uvs', [])
    final_uvs = output['corner_uvs']
    assert len(final_uvs) == (len(final_faces) if input_uvs else 0)
    anchors = set(protected_vertices)
    for i, j in enumerate(face_map):
        if j == -1:
            continue
        assert output['materials'][j] == original_materials[i]
        if input_uvs:
            for corner, vertex in enumerate(source_faces[i]):
                if vertex in anchors:
                    assert final_faces[j][corner] == vertex_map[vertex]
                    assert final_uvs[j][corner] == input_uvs[i][corner], 'protected corner UV changed'
    assert np.isfinite(final_uvs).all()

    input_attrs = job.get('attributes', [])
    assert len(input_attrs) == len(output['attributes'])
    for orig, final in zip(input_attrs, output['attributes']):
        for name in ['name', 'width', 'interpolation']:
            assert orig[name] == final[name]
        rows = np.array(final['values'])
        assert rows.shape == (len(q), final['width'])
        assert np.isfinite(rows).all()
        if final['interpolation'] == 'unit':
            np.testing.assert_allclose(np.linalg.norm(rows, axis=1), 1, atol=1e-12, rtol=0)
        if final['interpolation'] == 'discrete':
            assert all(final['values'][v] == orig['values'][i]
                       for i, v in enumerate(vertex_map) if v >= 0)
        if final['interpolation'] == 'linear':
            for i in protected_vertices:
                assert final['values'][vertex_map[i]] == orig['values'][i]

    return dict(
        before=before, after=after, protected_edges=len(protected),
        protected_vertices=len(protected_vertices), max_protected_vertex_drift=drift,
        report={k: v for k, v in report.items() if k not in {'face_map', 'vertex_map'}},
    )


def check_least_squares(job, output):
    """Use plane residuals and an SVD-based solve for a unique first contraction."""
    points = np.asarray(job['positions'])
    origin = (points.min(axis=0) + points.max(axis=0)) * .5
    scale = np.abs(points - origin).max()
    points = (points - origin) / scale
    faces = np.asarray(job['triangles'])
    triangles = points[faces]
    normals = np.cross(triangles[:, 1] - triangles[:, 0], triangles[:, 2] - triangles[:, 0])
    normals /= np.linalg.norm(normals, axis=1)[:, None]
    offsets = np.einsum('ij,ij->i', normals, triangles[:, 0])
    _, edges, *_ = audit(job['positions'], job['triangles'])
    candidates = []
    for a, b in edges:
        incident = np.concatenate([np.flatnonzero((faces == v).any(axis=1)) for v in (a, b)])
        matrix, rhs = normals[incident], offsets[incident]
        point, _, rank, _ = np.linalg.lstsq(matrix, rhs, rcond=None)
        assert rank == 3
        residual = matrix @ point - rhs
        candidates.append((float(residual @ residual), (a, b), point))
    candidates.sort(key=lambda candidate: candidate[0])
    cost, (keep, remove), point = candidates[0]
    assert candidates[1][0] - cost > 1e-3
    assert np.linalg.norm(point - (points[keep] + points[remove]) / 2) > 1e-3
    assert output['vertex_map'][remove] == -1
    placed = output['positions'][output['vertex_map'][keep]]
    np.testing.assert_allclose(placed, point * scale + origin, rtol=0, atol=1e-12)
    np.testing.assert_allclose(output['operations'][0]['max_quadric_cost'], cost, rtol=0, atol=1e-12)
    return dict(edge=[keep, remove], normalized_cost=cost)


def main():
    run(['moon', 'build', '--target', 'js', '--deny-warn'], target='js')
    artifacts = ROOT / 'artifacts'
    artifacts.mkdir(exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix='qem-', dir=artifacts))
    rows = []

    def execute(name, job, good=True):
        source = work / f'{name}-input.json'
        result = work / f'{name}-output.json'
        data = json.dumps(job, separators=(',', ':'), allow_nan=False).encode()
        source.write_bytes(data)
        proc = subprocess.run(
            ['node', str(ROOT / 'tools/moonsurface.mjs'), str(source), '--out', str(result)],
            capture_output=True, encoding='utf-8', timeout=60,
        )
        assert proc.returncode == (0 if good else 2), (name, proc.stdout, proc.stderr)
        assert source.read_bytes() == data
        if good:
            content = result.read_bytes()
            return json.loads(content), sha256(data).hexdigest(), sha256(content).hexdigest()
        assert json.loads(proc.stdout)['ok'] is False and not result.exists()

    folded = folded_grid()
    for name, target, limit in [('avocado', 560, .02), ('suzanne', 3000, .02),
                                ('folded', 140, 1e-9)]:
        job = (folded if name == 'folded' else
               json.loads((ROOT / 'fixtures' / 'real' / name / 'input.json').read_bytes()))
        job['operations'] = [dict(kind='simplify_qem', target_faces=target)]
        output, source_hash, output_hash = execute(name, job)
        case = check_result(job, output)
        report = case['report']
        assert report['stop'] == 'target_reached' and report['output_faces'] == target, (name, report)
        distance = surface_distance(job, output)
        assert distance['max_over_diagonal'] < limit, (name, distance)
        assert execute(name + '-repeat', job)[2] == output_hash
        rows.append(dict(name=name, distance=distance, input_sha256=source_hash,
                         output_sha256=output_hash, **case))
        print(f"{name}: {report['input_faces']} -> {target}, "
              f"{case['protected_edges']} protected edges, "
              f"sampled deviation {distance['max_over_diagonal']:.5%} of diagonal", flush=True)

    octahedron = dict(
        format='moonsurface-model/1', sharp_angle=180,
        positions=[[1., .1, 0], [0, 1.2, .2], [-.8, 0, 0], [0, -1.4, -.1],
                   [.1, .2, 1.5], [-.1, -.1, -.7]],
        triangles=[[4, 0, 1], [4, 1, 2], [4, 2, 3], [4, 3, 0],
                   [5, 1, 0], [5, 2, 1], [5, 3, 2], [5, 0, 3]],
        operations=[dict(kind='simplify_qem', target_faces=6)],
    )
    output, source_hash, output_hash = execute('octahedron', octahedron)
    case = check_result(octahedron, output)
    assert case['report']['stop'] == 'target_reached' and case['report']['attempts'] == 1
    least_squares = check_least_squares(octahedron, output)
    rows.append(dict(name='octahedron', input_sha256=source_hash, output_sha256=output_hash,
                     independent_least_squares=least_squares, **case))

    triangle = dict(format='moonsurface-model/1', positions=[[0, 0, 0], [1, 0, 0], [0, 1, 0]],
                    triangles=[[0, 1, 2]])
    for name, job, budget, expected_faces, expected_stop in [
        ('protected', triangle, 100, 1, 'no_legal_candidate'),
        ('budget', folded, 0, 160, 'attempt_budget'),
    ]:
        job['operations'] = [dict(kind='simplify_qem', target_faces=0, max_attempts=budget)]
        output, source_hash, output_hash = execute(name, job)
        case = check_result(job, output)
        assert case['report']['output_faces'] == expected_faces
        assert case['report']['stop'] == expected_stop
        assert case['report']['attempts'] == 0
        rows.append(dict(name=name, input_sha256=source_hash, output_sha256=output_hash, **case))

    rejected = {
        'missing-target': {},
        'negative-target': {'target_faces': -1},
        'fractional-target': {'target_faces': .5},
        'invalid-budget': {'target_faces': 0, 'max_attempts': 200_001},
    }
    for name, options in rejected.items():
        execute(name, dict(triangle, operations=[dict(kind='simplify_qem', **options)]), good=False)

    report = dict(evidence_base('js', [['python', 'tools/qem_verify.py']]),
                  status='passed', cases=rows, rejected_jobs=list(rejected), workspace=str(work))
    (artifacts / 'qem-js.json').write_text(json.dumps(report, indent=2) + '\n', encoding='utf-8')
    print(f'QEM file jobs: {len(rows)} checked, {len(rejected)} invalid jobs rejected', flush=True)


if __name__ == '__main__':
    main()
