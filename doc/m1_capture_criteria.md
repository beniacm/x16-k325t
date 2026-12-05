# Capture criteria for milestone-1 (and later) board frames

Implemented by `k325t/tools/m1_check.py frame`; self-test `k325t/tools/m1_check_selftest.py`.  The
model fits a full 3x3 colour matrix because HDMI capture chains mix channels; every fit parameter is
bounded so that a black or flat frame cannot pass.

## The model
Reference = the simulated 640x480 frame (`doc/m1_reference_frame.png`, raw RGB SHA-256
`cf14d236...b1`).  Patches = every 13x13 area of one flat colour on a 16-pixel grid (644 patches,
71 distinct colours, 12 of them inside the marker block).  Capture of any size: patch centres are
mapped by the size ratio plus one offset of up to +-8 capture pixels, the one with the highest luma
correlation coefficient over a 640/8 x 480/8 grid of the whole picture.  Capture value of a patch =
mean of a (2 x scale + 1)^2 area.  Colour model: capture = M x reference + o (3x3 matrix + offset,
least squares over all patches outside the marker block), predictions clipped to 0..255.

## PASS needs every one of
| # | criterion | value | catches |
|---|---|---|---|
| 1 | luma correlation of the aligned capture with the reference | >= 0.90 | another picture, no signal |
| 2 | standard deviation of the capture's patch lumas | >= 40 | black, grey, flat frames |
| 3 | distinct reference colours outside the marker | >= 20 | (reference sanity) |
| 4 | diagonal of M | each in 0.70 .. 1.40 | lost / swapped channels, degenerate fits |
| 5 | off-diagonal of M | each within +-0.30 | swapped channels |
| 6 | det(M) | 0.50 .. 2.00 | degenerate fits |
| 7 | offset o | each within +-48 | level shifts beyond limited range |
| 8 | patches within +-28 per channel of the prediction | >= 97 % | local damage |
| 9 | median error of every distinct reference colour | <= 28 | one wrong palette entry |
| 10 | marker block (12 patches) | all at the predicted green (`--restore`: red) | the control |

Sensitivity (self-test): a palette entry wrong by 2 of 15 levels (34 of 255) on a channel the
chain does not clip is caught by #9 (both +2 and -2); red/blue swapped is caught by #4/#5/#6;
black and uniform grey by #1/#2/#4/#6.  Limit: a channel the capture chain saturates (prediction
clipped at 255, e.g. a full red read with the chain's +11 % green-to-red leak) cannot show an error
that stays above the clip; such errors are only visible on the other channels.

## Results on board captures (milestone 1, December 2026; captures not in this repository)
| capture | plain | `--restore` |
|---|---|---|
| m1.png, m1_back.png, r2_loaded.png, r2_reset_3s.png | PASS (100 % of patches, worst channel error 22.9, mean 6.7; M = [0.999 0.115 0.013; -0.052 1.206 -0.045; 0.014 0.053 1.029], o = [-16.6 -11.9 -12.5], det 1.248) | FAIL (marker not red) |
| m1_red.png | FAIL (marker not green) | PASS |
| m1_reset.png, r2_reset_1s.png (black) | FAIL (#1, #2, #4, #6) | FAIL |
| base_mega65.png (another picture) | FAIL | FAIL |
