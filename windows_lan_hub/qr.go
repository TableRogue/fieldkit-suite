package main

import (
	"fmt"
	"strings"
)

type qrVersionSpec struct {
	version    int
	size       int
	dataBytes  int
	ecBytes    int
	alignCoord int
}

// ISO/IEC 18004 QR Code Versions 1-5, Error Correction Level L (single block).
var qrVersionsL = []qrVersionSpec{
	{version: 1, size: 21, dataBytes: 19, ecBytes: 7, alignCoord: 0},
	{version: 2, size: 25, dataBytes: 34, ecBytes: 10, alignCoord: 18},
	{version: 3, size: 29, dataBytes: 55, ecBytes: 15, alignCoord: 22},
	{version: 4, size: 33, dataBytes: 80, ecBytes: 20, alignCoord: 26},
	{version: 5, size: 37, dataBytes: 108, ecBytes: 26, alignCoord: 30},
}

func gfMul(x, y byte) byte {
	var z byte
	for i := 7; i >= 0; i-- {
		if z&0x80 != 0 {
			z = (z << 1) ^ 0x1D
		} else {
			z <<= 1
		}
		if (y>>uint(i))&1 != 0 {
			z ^= x
		}
	}
	return z
}

func rsGeneratorPoly(degree int) []byte {
	poly := make([]byte, degree)
	poly[degree-1] = 1
	root := byte(1)
	for i := 0; i < degree; i++ {
		for j := 0; j < degree; j++ {
			poly[j] = gfMul(poly[j], root)
			if j+1 < degree {
				poly[j] ^= poly[j+1]
			}
		}
		root = gfMul(root, 2)
	}
	return poly
}

func rsComputeRemainder(data []byte, ecLen int) []byte {
	gen := rsGeneratorPoly(ecLen)
	rem := make([]byte, ecLen)
	for _, b := range data {
		factor := b ^ rem[0]
		copy(rem, rem[1:])
		rem[ecLen-1] = 0
		for i := 0; i < ecLen; i++ {
			rem[i] ^= gfMul(gen[i], factor)
		}
	}
	return rem
}

func qrFormatBitsL(mask int) int {
	// EC Level L = 01
	data := (0x01 << 3) | (mask & 0x07)
	rem := data
	for i := 0; i < 10; i++ {
		rem = (rem << 1) ^ ((rem >> 9) * 0x537)
	}
	return ((data << 10) | rem) ^ 0x5412
}

// encodeQRMatrix encodes UTF-8 text into a standard QR matrix (Versions 1-4, EC Level L).
func encodeQRMatrix(text string) ([][]bool, error) {
	raw := []byte(text)
	var spec *qrVersionSpec
	for i := range qrVersionsL {
		// Byte mode overhead: 4-bit mode + 8-bit length = 12 bits -> 2 bytes worst-case with terminator
		maxPayload := qrVersionsL[i].dataBytes - 2
		if len(raw) <= maxPayload {
			spec = &qrVersionsL[i]
			break
		}
	}
	if spec == nil {
		return nil, fmt.Errorf("qr payload too long (%d bytes)", len(raw))
	}

	// Build bit buffer: Mode 0100 (byte), 8-bit length, payload bytes, terminator, padding.
	bits := make([]bool, 0, spec.dataBytes*8)
	appendBits := func(val, count int) {
		for i := count - 1; i >= 0; i-- {
			bits = append(bits, ((val>>uint(i))&1) != 0)
		}
	}
	appendBits(0x4, 4)
	appendBits(len(raw), 8)
	for _, b := range raw {
		appendBits(int(b), 8)
	}
	totalDataBits := spec.dataBytes * 8
	for i := 0; i < 4 && len(bits) < totalDataBits; i++ {
		bits = append(bits, false)
	}
	for len(bits)%8 != 0 {
		bits = append(bits, false)
	}

	dataCodewords := make([]byte, 0, spec.dataBytes)
	for i := 0; i < len(bits); i += 8 {
		var b byte
		for j := 0; j < 8; j++ {
			b <<= 1
			if bits[i+j] {
				b |= 1
			}
		}
		dataCodewords = append(dataCodewords, b)
	}
	padBytes := []byte{0xEC, 0x11}
	for padIdx := 0; len(dataCodewords) < spec.dataBytes; padIdx++ {
		dataCodewords = append(dataCodewords, padBytes[padIdx%2])
	}

	ecCodewords := rsComputeRemainder(dataCodewords, spec.ecBytes)
	allCodewords := append(dataCodewords, ecCodewords...)

	size := spec.size
	modules := make([][]bool, size)
	isFunc := make([][]bool, size)
	for r := 0; r < size; r++ {
		modules[r] = make([]bool, size)
		isFunc[r] = make([]bool, size)
	}

	setFunc := func(r, c int, dark bool) {
		if r >= 0 && r < size && c >= 0 && c < size {
			modules[r][c] = dark
			isFunc[r][c] = true
		}
	}

	// Timing patterns
	for i := 0; i < size; i++ {
		setFunc(6, i, i%2 == 0)
		setFunc(i, 6, i%2 == 0)
	}

	// Finder patterns + 1-module white separators
	drawFinder := func(centerR, centerC int) {
		for dr := -4; dr <= 4; dr++ {
			for dc := -4; dc <= 4; dc++ {
				dist := dr
				if dist < 0 {
					dist = -dist
				}
				ad := dc
				if ad < 0 {
					ad = -ad
				}
				if ad > dist {
					dist = ad
				}
				dark := dist != 2 && dist != 4
				setFunc(centerR+dr, centerC+dc, dark)
			}
		}
	}
	drawFinder(3, 3)
	drawFinder(3, size-4)
	drawFinder(size-4, 3)

	// Alignment pattern (Versions 2-4 have a single alignment pattern at (alignCoord, alignCoord))
	if spec.alignCoord > 0 {
		for dr := -2; dr <= 2; dr++ {
			for dc := -2; dc <= 2; dc++ {
				dist := dr
				if dist < 0 {
					dist = -dist
				}
				ad := dc
				if ad < 0 {
					ad = -ad
				}
				if ad > dist {
					dist = ad
				}
				setFunc(spec.alignCoord+dr, spec.alignCoord+dc, dist != 1)
			}
		}
	}

	// Reserve format info cells + dark module
	writeFormat := func(mask int) {
		fmtBits := qrFormatBitsL(mask)
		bit := func(i int) bool { return ((fmtBits >> uint(i)) & 1) != 0 }
		for i := 0; i <= 5; i++ {
			setFunc(i, 8, bit(i))
		}
		setFunc(7, 8, bit(6))
		setFunc(8, 8, bit(7))
		setFunc(8, 7, bit(8))
		for i := 9; i < 15; i++ {
			setFunc(8, 14-i, bit(i))
		}
		for i := 0; i < 8; i++ {
			setFunc(8, size-1-i, bit(i))
		}
		for i := 8; i < 15; i++ {
			setFunc(size-15+i, 8, bit(i))
		}
		setFunc(size-8, 8, true) // Dark module
	}
	writeFormat(0)

	// Place codeword bits in standard zigzag pattern
	bitIndex := 0
	totalBits := len(allCodewords) * 8
	upward := true
	for right := size - 1; right >= 1; right -= 2 {
		if right == 6 {
			right = 5
		}
		for step := 0; step < size; step++ {
			r := step
			if upward {
				r = size - 1 - step
			}
			for dx := 0; dx < 2; dx++ {
				c := right - dx
				if isFunc[r][c] {
					continue
				}
				var dark bool
				if bitIndex < totalBits {
					dark = ((allCodewords[bitIndex/8] >> uint(7-(bitIndex%8))) & 1) != 0
					bitIndex++
				}
				modules[r][c] = dark
			}
		}
		upward = !upward
	}

	// Evaluate masks 0-7 and pick lowest penalty score
	maskMatches := func(mask, r, c int) bool {
		switch mask {
		case 0:
			return (r+c)%2 == 0
		case 1:
			return r%2 == 0
		case 2:
			return c%3 == 0
		case 3:
			return (r+c)%3 == 0
		case 4:
			return (r/2+c/3)%2 == 0
		case 5:
			return (r*c)%2+(r*c)%3 == 0
		case 6:
			return ((r*c)%2+(r*c)%3)%2 == 0
		default:
			return ((r+c)%2+(r*c)%3)%2 == 0
		}
	}

	applyMask := func(mask int) {
		for r := 0; r < size; r++ {
			for c := 0; c < size; c++ {
				if !isFunc[r][c] && maskMatches(mask, r, c) {
					modules[r][c] = !modules[r][c]
				}
			}
		}
	}

	penalty := func() int {
		score := 0
		// Horizontal & vertical runs
		for r := 0; r < size; r++ {
			runColor := modules[r][0]
			runLen := 1
			for c := 1; c < size; c++ {
				if modules[r][c] == runColor {
					runLen++
				} else {
					if runLen >= 5 {
						score += 3 + (runLen - 5)
					}
					runColor = modules[r][c]
					runLen = 1
				}
			}
			if runLen >= 5 {
				score += 3 + (runLen - 5)
			}
		}
		for c := 0; c < size; c++ {
			runColor := modules[0][c]
			runLen := 1
			for r := 1; r < size; r++ {
				if modules[r][c] == runColor {
					runLen++
				} else {
					if runLen >= 5 {
						score += 3 + (runLen - 5)
					}
					runColor = modules[r][c]
					runLen = 1
				}
			}
			if runLen >= 5 {
				score += 3 + (runLen - 5)
			}
		}
		// 2x2 blocks
		for r := 0; r < size-1; r++ {
			for c := 0; c < size-1; c++ {
				v := modules[r][c]
				if v == modules[r][c+1] && v == modules[r+1][c] && v == modules[r+1][c+1] {
					score += 3
				}
			}
		}
		// Rule 3: 1:1:3:1:1 finder-like pattern preceded or followed by 4 light modules
		matchFinderLike := func(get func(i int) bool, fixed int) int {
			_ = fixed
			count := 0
			for i := 0; i <= size-11; i++ {
				if get(i) && !get(i+1) && get(i+2) && get(i+3) && get(i+4) && !get(i+5) && get(i+6) &&
					!get(i+7) && !get(i+8) && !get(i+9) && !get(i+10) {
					count++
				}
				if !get(i) && !get(i+1) && !get(i+2) && !get(i+3) &&
					get(i+4) && !get(i+5) && get(i+6) && get(i+7) && get(i+8) && !get(i+9) && get(i+10) {
					count++
				}
			}
			return count * 40
		}
		for r := 0; r < size; r++ {
			row := r
			score += matchFinderLike(func(c int) bool { return modules[row][c] }, r)
		}
		for c := 0; c < size; c++ {
			col := c
			score += matchFinderLike(func(r int) bool { return modules[r][col] }, c)
		}
		// Dark balance
		darkCount := 0
		for r := 0; r < size; r++ {
			for c := 0; c < size; c++ {
				if modules[r][c] {
					darkCount++
				}
			}
		}
		total := size * size
		k := (darkCount*20 - total*10)
		if k < 0 {
			k = -k
		}
		score += (k / total) * 10
		return score
	}

	bestMask := 0
	bestPenalty := 1 << 30
	for m := 0; m < 8; m++ {
		applyMask(m)
		writeFormat(m)
		p := penalty()
		if p < bestPenalty {
			bestPenalty = p
			bestMask = m
		}
		applyMask(m)
	}
	applyMask(bestMask)
	writeFormat(bestMask)
	return modules, nil
}

// renderQRSVG renders a clean SVG QR code with a 4-module quiet zone.
func renderQRSVG(text string) (string, error) {
	matrix, err := encodeQRMatrix(text)
	if err != nil {
		return "", err
	}
	size := len(matrix)
	border := 4
	view := size + border*2

	var b strings.Builder
	fmt.Fprintf(&b, `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" shape-rendering="crispEdges">`, view, view)
	fmt.Fprintf(&b, `<rect width="%d" height="%d" fill="#FFFFFF"/>`, view, view)
	b.WriteString(`<path fill="#18181B" d="`)
	for r := 0; r < size; r++ {
		for c := 0; c < size; c++ {
			if matrix[r][c] {
				fmt.Fprintf(&b, "M%d,%dh1v1h-1z", c+border, r+border)
			}
		}
	}
	b.WriteString(`"/></svg>`)
	return b.String(), nil
}
