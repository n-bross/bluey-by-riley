# Keramik, der Roboter

![Keramik](previews/keramik-robot.jpg)

Das Modell steht in `design/robot/`:

| Datei | Wofür |
| --- | --- |
| `keramik.blend` | das bearbeitbare Modell für Blender |
| `build_robot.py` | baut das Modell, die Bilder und die Teile für die App |
| `make_icon.py` | macht daraus die Symbole für Mac und iPhone |
| `check-gaps.html` | misst den kleinsten Abstand zwischen allen Teilen in jeder Bewegung |

```sh
B=/Applications/Blender.app/Contents/MacOS/Blender
$B -b --factory-startup --python design/robot/build_robot.py -- --export --blend   # App-Teile und .blend
$B -b --factory-startup --python design/robot/build_robot.py -- --render /tmp/bilder
$B -b --factory-startup --python design/robot/build_robot.py -- --icon /tmp/robot.png && python3 design/robot/make_icon.py /tmp/robot.png
```

`--export` schreibt `vendor/keramik-3d/keramik-body.js`. Änderungen in der `.blend` von Hand landen nicht in der App, maßgeblich ist das Skript.

## Regeln für die Form

- Kapselkopf, eckiger Körper mit Bogen zwischen den Füßen, runde Luke am Bauch, kurze Arme mit Fäustlingen.
- Kein Teil berührt ein anderes. Alle Nachbarn sind mit derselben Fuge (`GAP`) voneinander abgezogen, aus den Fugen kommt das Licht.
- Die Arme sind starr. Sie gleiten und drehen sich, aber sie werden nie länger.
- Werkzeuge holt er mit der Hand aus der Luke.
- Licht: blau normal, orange wenn etwas auf dich wartet, rot wenn es ernst ist, grün wenn es geklappt hat.

In der App bewegt ihn `vendor/keramik-3d/keramik-3d.js`. Mit `window.KA_BODY` zeigt es den ganzen Roboter (Mac), ohne nur den Kopf (iPhone).
