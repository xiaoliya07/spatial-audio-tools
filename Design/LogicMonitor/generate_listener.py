"""Derive the Logic monitor's smooth bust from the project's existing FBHead mesh.

Run with Python, NumPy and SciPy. The source asset remains unchanged for Dolby.
"""
from pathlib import Path
from collections import Counter
import numpy as np
from scipy.sparse import coo_matrix

ROOT = Path(__file__).resolve().parents[2]
lines = (ROOT / 'Spatial Audio Tools/FBHead.obj').read_text().splitlines()
vertices = np.array([[float(x) for x in line.split()[1:4]] for line in lines if line.startswith('v ')])
faces = np.array([[int(x.split('/')[0]) - 1 for x in line.split()[1:]] for line in lines if line.startswith('f ')])
# OBJ repeats vertices at UV seams. Weld them before smoothing and rebuilding
# normals, otherwise the centerline opens into a visible slit.
vertices, inverse = np.unique(np.round(vertices, 6), axis=0, return_inverse=True)
faces = inverse[faces]
edges = np.concatenate([faces[:, [0, 1]], faces[:, [1, 2]], faces[:, [2, 0]]])
counts = Counter(tuple(sorted(edge)) for edge in edges)
boundary = np.unique([v for edge, count in counts.items() if count == 1 for v in edge])
# Remove small facial ridges while retaining the skull, ears and nose silhouette.
rows = np.concatenate([edges[:, 0], edges[:, 1]])
cols = np.concatenate([edges[:, 1], edges[:, 0]])
adjacency = coo_matrix((np.ones(len(rows)), (rows, cols)), shape=(len(vertices), len(vertices))).tocsr()
degree = np.asarray(adjacency.sum(axis=1))
for _ in range(55):
    smoothed = adjacency @ vertices / degree
    smoothed[boundary] = vertices[boundary]
    vertices += (smoothed - vertices) * .45
# Replace the slanted neck cut with a flat, gently flared shoulder base.
neck_top, base = -1.0, -1.737236
center_z = -.19
angles = np.arctan2(vertices[:, 2] - center_z, vertices[:, 0])
neck_boundary = boundary[vertices[boundary, 1] < -.9]
order = np.argsort(angles[neck_boundary])
b_angles = angles[neck_boundary][order]
b_heights = vertices[neck_boundary, 1][order]
bottom = np.interp(angles, np.r_[b_angles[-1]-2*np.pi,b_angles,b_angles[0]+2*np.pi], np.r_[b_heights[-1],b_heights,b_heights[0]])
t = np.clip((neck_top - vertices[:,1]) / (neck_top - bottom), 0, 1)
mask = vertices[:,1] < neck_top
flare = .5 - .5 * np.cos(np.pi * t)
rx = .55 + 1.07 * flare
rz = .53 + .10 * flare
vertices[mask,0] = (rx * np.cos(angles))[mask]
vertices[mask,2] = (center_z + rz * np.sin(angles))[mask]
vertices[mask,1] = (neck_top + (base - neck_top) * t)[mask]
# Place the base just above the floor while keeping the shared listener origin.
# Relax the join between the neck and shoulder surface, preserving the base.
for _ in range(25):
    delta = adjacency @ vertices / degree - vertices
    delta[boundary] = 0
    delta[vertices[:,1] > -.65] = 0
    vertices += delta * .45
upper = np.clip((vertices[:,1] + 1.4) / .6, 0, 1)
vertices[:,0] *= 1 - .05 * upper
vertices[:,1] += .75
vertices[:,2] -= .20
normals = np.zeros_like(vertices)
face_normals = np.cross(vertices[faces[:,1]]-vertices[faces[:,0]],vertices[faces[:,2]]-vertices[faces[:,0]])
for col in range(3):
    np.add.at(normals, faces[:,col], face_normals)
normals /= np.maximum(1e-12,np.linalg.norm(normals,axis=1,keepdims=True))
output = ROOT / 'Spatial Audio Tools/LogicListener.obj'
with output.open('w') as f:
    f.write('# Derived from FBHead.obj by Design/LogicMonitor/generate_listener.py\no LogicListener\n')
    for v in vertices: f.write('v %.6f %.6f %.6f\n' % tuple(v))
    for n in normals: f.write('vn %.6f %.6f %.6f\n' % tuple(n))
    for face in faces + 1: f.write('f ' + ' '.join(f'{v}//{v}' for v in face) + '\n')
print(output)
