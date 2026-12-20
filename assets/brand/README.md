# Pomni artwork

[The full-colour mark](pomni.png) uses Pomni's face from [The Amazing Digital Circus, pilot, 02:08](https://www.youtube.com/watch?v=HwAPLk_sQ3w&t=128s), created by Gooseworx and produced by GLITCH Productions. The source frame was captured at 128.400 seconds. The cutout in `pomni-face.png` keeps the original expression, hat and bells. The purple background and shadow are added separately.

The name is a nod to the character. This is an independent project. The character and still belong to their respective owners and are separate from the code's GPL licence.

The macOS app uses the square artwork in `Resources/AppIcon.icns`. The social preview uses [the wordmark](launch.svg). The [small template](status.svg) keeps the silhouette and eyes legible at 14 and 18 points, with macOS supplying the colour.

Run `./Scripts/generate-brand-assets.sh` from the repository root on macOS with ImageMagick 7, librsvg and `iconutil` on your path. It rebuilds the application icon, bundled PDFs, website assets and social preview from these sources.
