// A NeXTcube in 3D for the home page: the one-foot magnesium cube in matte black,
// its recessed plinth, the two vertical drive bays on the front, the vent slots and
// port panel on the back, and a tilted-cube badge. Drag to turn it.
import * as THREE from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { RoomEnvironment } from "three/addons/environments/RoomEnvironment.js";
import { RoundedBoxGeometry } from "three/addons/geometries/RoundedBoxGeometry.js";

const holder = document.getElementById("cube3d");
const canvas = holder.querySelector("canvas");
const still = matchMedia("(prefers-reduced-motion: reduce)").matches;

let renderer;
try {
  renderer = new THREE.WebGLRenderer({ canvas, antialias: true, alpha: true });
} catch {
  throw new Error("WebGL unavailable; the icon stays.");
}
renderer.setPixelRatio(Math.min(devicePixelRatio, 2));
renderer.toneMapping = THREE.ACESFilmicToneMapping;
renderer.toneMappingExposure = 1.3;

const scene = new THREE.Scene();
scene.environment = new THREE.PMREMGenerator(renderer).fromScene(new RoomEnvironment(), 0.04).texture;
scene.environmentIntensity = 0.8;

const camera = new THREE.PerspectiveCamera(27, 1, 0.1, 50);
camera.position.set(2.35, 1.55, 2.75);

// Painted magnesium: near black, slightly grainy, a soft sheen.
function grain(size, lo, hi) {
  const c = document.createElement("canvas");
  c.width = c.height = size;
  const g = c.getContext("2d");
  const img = g.createImageData(size, size);
  for (let i = 0; i < img.data.length; i += 4) {
    const v = lo + Math.random() * (hi - lo);
    img.data[i] = img.data[i + 1] = img.data[i + 2] = v;
    img.data[i + 3] = 255;
  }
  g.putImageData(img, 0, 0);
  const t = new THREE.CanvasTexture(c);
  t.wrapS = t.wrapT = THREE.RepeatWrapping;
  t.repeat.set(3, 3);
  return t;
}
const skin = new THREE.MeshStandardMaterial({
  color: 0x2e2e31, roughness: 0.62, metalness: 0.3, roughnessMap: grain(256, 150, 230),
});
const recess = new THREE.MeshStandardMaterial({ color: 0x050505, roughness: 0.9, metalness: 0.1 });
const trim = new THREE.MeshStandardMaterial({ color: 0x3a3a3d, roughness: 0.45, metalness: 0.45 });

const cube = new THREE.Group();
scene.add(cube);

// Body (12 in = 1 unit) on a slightly smaller plinth.
const plinth = 0.035;
const body = new THREE.Mesh(new RoundedBoxGeometry(1, 1 - plinth, 1, 5, 0.014), skin);
body.position.y = plinth + (1 - plinth) / 2;
cube.add(body);
const base = new THREE.Mesh(new THREE.BoxGeometry(0.94, plinth, 0.94), recess);
base.position.y = plinth / 2;
cube.add(base);

const box = (w, h, d, m, x, y, z) => {
  const mesh = new THREE.Mesh(new THREE.BoxGeometry(w, h, d), m);
  mesh.position.set(x, y, z);
  cube.add(mesh);
  return mesh;
};
const front = 0.5;

// Front: two vertical drive bays near the right edge, each a dark recess in a
// thin frame. The left bay holds the optical drive slot and its eject button.
for (const [i, x] of [0.235, 0.355].entries()) {
  const y = plinth + 0.5, h = 0.5, w = 0.1;
  box(w + 0.012, h + 0.012, 0.004, trim, x, y, front + 0.001);
  box(w, h, 0.004, recess, x, y, front + 0.0025);
  if (i === 0) {
    box(0.012, h - 0.12, 0.003, skin, x, y + 0.02, front + 0.0045);
    box(0.03, 0.012, 0.004, trim, x, y - h / 2 + 0.035, front + 0.0045);
  } else {
    box(w - 0.02, h - 0.02, 0.003, skin, x, y, front + 0.0042);
  }
}

// Badge: a small black cube tilted on the front face, lower left.
{
  const c = document.createElement("canvas");
  c.width = c.height = 256;
  const g = c.getContext("2d");
  g.translate(128, 128);
  g.rotate(-28 * Math.PI / 180);
  const grad = g.createLinearGradient(-90, -90, 90, 90);
  grad.addColorStop(0, "#2c2c2e");
  grad.addColorStop(1, "#050505");
  g.fillStyle = grad;
  g.fillRect(-88, -88, 176, 176);
  g.strokeStyle = "#5a5a5e";
  g.lineWidth = 3;
  g.strokeRect(-88, -88, 176, 176);
  g.font = "bold 84px Helvetica, Arial, sans-serif";
  g.textAlign = "center";
  g.textBaseline = "middle";
  g.fillStyle = "#c73ba2";
  g.fillText("X", -26, 22);
  g.fillStyle = "#f2c230";
  g.fillText("T", 30, 22);
  g.font = "300 42px Helvetica Neue, Helvetica, Arial, sans-serif";
  g.fillStyle = "#d9d9db";
  g.fillText("Mac", 0, -50);
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 8;
  const badge = new THREE.Mesh(
    new THREE.PlaneGeometry(0.13, 0.13),
    new THREE.MeshStandardMaterial({ map: tex, transparent: true, roughness: 0.35, metalness: 0.4 }),
  );
  badge.position.set(-0.36, plinth + 0.11, front + 0.003);
  cube.add(badge);
}

// Back: rows of vent slots up top, the port panel below.
for (let r = 0; r < 9; r++) {
  for (const x of [-0.2, 0.2]) {
    box(0.34, 0.012, 0.004, recess, x, 0.86 - r * 0.032, -front - 0.002);
  }
}
box(0.62, 0.2, 0.004, trim, 0, plinth + 0.17, -front - 0.001);
box(0.6, 0.18, 0.004, recess, 0, plinth + 0.17, -front - 0.0025);
[[-0.24, 0.07], [-0.15, 0.05], [-0.07, 0.05], [0.02, 0.09], [0.13, 0.06], [0.22, 0.05]].forEach(([x, w], i) => {
  box(w, i % 2 ? 0.035 : 0.05, 0.004, trim, x, plinth + 0.17, -front - 0.004);
});

// Soft contact shadow.
{
  const c = document.createElement("canvas");
  c.width = c.height = 128;
  const g = c.getContext("2d");
  const grad = g.createRadialGradient(64, 64, 10, 64, 64, 64);
  grad.addColorStop(0, "rgba(0,0,0,0.85)");
  grad.addColorStop(1, "rgba(0,0,0,0)");
  g.fillStyle = grad;
  g.fillRect(0, 0, 128, 128);
  const shadow = new THREE.Mesh(
    new THREE.PlaneGeometry(2.1, 2.1),
    new THREE.MeshBasicMaterial({ map: new THREE.CanvasTexture(c), transparent: true, depthWrite: false }),
  );
  shadow.rotation.x = -Math.PI / 2;
  shadow.position.y = 0.001;
  scene.add(shadow);
}

// Lights: a cool key from the upper left, a gray rim from behind.
const key = new THREE.DirectionalLight(0xf2f4ff, 2.2);
key.position.set(-2, 3, 2.5);
scene.add(key);
const rim = new THREE.DirectionalLight(0xaab0c0, 1.6);
rim.position.set(2.5, 1.5, -3);
scene.add(rim);
scene.add(new THREE.AmbientLight(0xffffff, 0.15));

cube.rotation.y = 0.15;

const controls = new OrbitControls(camera, canvas);
controls.target.set(0, 0.46, 0);
controls.enableZoom = false;
controls.enablePan = false;
controls.enableDamping = true;
controls.minPolarAngle = 0.55;
controls.maxPolarAngle = 1.45;
controls.autoRotate = !still && !new URLSearchParams(location.search).has("still");
controls.autoRotateSpeed = 0.9;
controls.update();

function resize() {
  const { width, height } = holder.getBoundingClientRect();
  renderer.setSize(width, height, false);
  camera.aspect = width / height;
  camera.updateProjectionMatrix();
}
new ResizeObserver(resize).observe(holder);
resize();

let visible = true;
new IntersectionObserver(([e]) => { visible = e.isIntersecting; }).observe(holder);
renderer.setAnimationLoop(() => {
  if (!visible) return;
  controls.update();
  renderer.render(scene, camera);
});
holder.classList.add("live");
