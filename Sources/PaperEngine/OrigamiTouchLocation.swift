import Foundation
import PaperModel

// Swift adaptation of Origami's render_layer_utils.cpp and types.cpp.
// Copyright (c) Meta Platforms, Inc. and affiliates. Apache 2.0 (see LICENSE-Origami).
// Matrix construction and inversion are adapted from gl-matrix:
//
// Copyright (c) 2015-2021, Brandon Jones, Colin MacKenzie IV.
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

/// Origami is built with clang's default `-ffp-contract=on`, which fuses `a * b + c`
/// within one C++ expression into a single-rounding multiply-add (`llvm.fmuladd`, an FMA
/// on arm64 even unoptimized). Each expression below repeats that fusion: the leftmost
/// product of a sum is fused with the product after it, and every later product with the
/// sum so far. Unfused, a touch on a tilted layer lands up to tens of ulps away.
enum OrigamiTouchLocation {
    typealias Mat4 = SIMD16<Double>
    static let identity: Mat4 = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]

    static func location(of point: Point2, at hit: ResolvedLayer.Hit, in root: ResolvedLayer) -> Point2 {
        var toRoot = identity
        // Accumulate from the touched layer up, excluding the root's own transform.
        func find(in node: ResolvedLayer) -> Size2? {
            if node.id == hit.layer, node.instance == hit.instance { return node.size }
            for child in node.children {
                guard let size = find(in: child) else { continue }
                accumulate(child, screenWidth: root.size.width, into: &toRoot)
                return size
            }
            return nil
        }
        guard let size = find(in: root) else {
            return Point2(x: point.x.clampedFinite, y: point.y.clampedFinite)
        }
        let local = apply(invert(toRoot), SIMD3(point.x, point.y, 0))
        return Point2(x: (local.x - size.width / 2).clampedFinite, y: (local.y - size.height / 2).clampedFinite)
    }

    // Add placement only after transforming about the pivot. Combining the two translations
    // rounds even a plain, unrotated layer's position when its pivot is fractional.
    static func accumulate(_ layer: ResolvedLayer, screenWidth: Double, into matrix: inout Mat4) {
        if let transform = layerTransform(layer, screenWidth: screenWidth) {
            matrix = multiply(transform, matrix)
        }
        let size = layer.size, anchor = layer.anchor, offset = layer.anchorOffset, position = layer.position
        matrix[12] += offset.x - size.width * anchor.x + position.x
        matrix[13] += offset.y - size.height * anchor.y + position.y
    }

    // FloatMat4::applyTo sets w to (w || 1.0), so there is no perspective divide.
    static func apply(_ m: Mat4, _ point: SIMD3<Double>) -> SIMD3<Double> {
        func coordinate(_ i: Int) -> Double {
            sum(m[i], point.x, m[i + 4], point.y, m[i + 8], point.z) + m[i + 12]
        }
        return SIMD3(coordinate(0), coordinate(1), coordinate(2))
    }

    /// render_layer_utils.cpp `layerTransform`: about the pivot (with no depth), rotation
    /// through a quaternion, and a perspective only for X or Y rotation or a Z position.
    private static func layerTransform(_ layer: ResolvedLayer, screenWidth: Double) -> Mat4? {
        let s = layer.scaleAxes, rx = layer.rotationX, ry = layer.rotationY, rz = layer.rotation, z = layer.positionZ
        let perspective = abs(z) >= .ulpOfOne || abs(rx) >= .ulpOfOne || abs(ry) >= .ulpOfOne
        guard s != SIMD3<Double>(repeating: 1) || rx != 0 || ry != 0 || rz != 0 || perspective else { return nil }
        let px = layer.pivot.x * layer.size.width, py = layer.pivot.y * layer.size.height
        let half = Double.pi / 2 / 180
        let sinX = sin(rx * half), cosX = cos(rx * half)
        let sinY = sin(ry * half), cosY = cos(ry * half)
        let sinZ = sin(rz * half), cosZ = cos(rz * half)
        let qx = fused(sinX * cosY, cosZ, -(cosX * sinY * sinZ))
        let qy = fused(cosX * sinY, cosZ, sinX * cosY * sinZ)
        let qz = fused(cosX * cosY, sinZ, -(sinX * sinY * cosZ))
        let qw = fused(cosX * cosY, cosZ, sinX * sinY * sinZ)
        let x2 = qx + qx, y2 = qy + qy, z2 = qz + qz
        let xx = qx * x2, xy = qx * y2, xz = qx * z2, yy = qy * y2, yz = qy * z2, zz = qz * z2
        let wx = qw * x2, wy = qw * y2, wz = qw * z2
        // MakeFromComponents: each axis's row is scaled by that axis.
        var m: Mat4 = [
            (1 - (yy + zz)) * s.x, (xy + wz) * s.x, (xz - wy) * s.x, 0,
            (xy - wz) * s.y, (1 - (xx + zz)) * s.y, (yz + wx) * s.y, 0,
            (xz + wy) * s.z, (yz - wx) * s.z, (1 - (xx + yy)) * s.z, (perspective ? -1 / screenWidth : 0) * s.z,
            px, py, 0, 1,
        ]
        // translateBy(-pivot, +z position)
        let t = (-px, -py, z)
        for i in 0..<4 {
            m[12 + i] = fused(m[8 + i], t.2, fused(m[i], t.0, m[4 + i] * t.1)) + m[12 + i]
        }
        return m
    }

    /// `a * b + c` rounded once.
    private static func fused(_ a: Double, _ b: Double, _ c: Double) -> Double {
        c.addingProduct(a, b)
    }

    /// `p0 * q0 + p1 * q1 + p2 * q2` as Origami's matrix expressions round it; a subtracted
    /// term is passed with its first factor negated, which is exact.
    private static func sum(_ p0: Double, _ q0: Double, _ p1: Double, _ q1: Double, _ p2: Double, _ q2: Double) -> Double {
        fused(p2, q2, fused(p0, q0, p1 * q1))
    }

    /// `FloatMat4::multiplyBy`: `a` applied after `b`.
    private static func multiply(_ a: Mat4, _ b: Mat4) -> Mat4 {
        var out = Mat4.zero
        for column in 0..<4 {
            let b0 = b[column * 4], b1 = b[column * 4 + 1], b2 = b[column * 4 + 2], b3 = b[column * 4 + 3]
            for row in 0..<4 {
                out[column * 4 + row] = fused(b3, a[12 + row], sum(b0, a[row], b1, a[4 + row], b2, a[8 + row]))
            }
        }
        return out
    }

    /// `FloatMat4::invert` (gl-matrix): the identity when the determinant is zero.
    static func invert(_ m: Mat4) -> Mat4 {
        let a00 = m[0], a01 = m[1], a02 = m[2], a03 = m[3]
        let a10 = m[4], a11 = m[5], a12 = m[6], a13 = m[7]
        let a20 = m[8], a21 = m[9], a22 = m[10], a23 = m[11]
        let a30 = m[12], a31 = m[13], a32 = m[14], a33 = m[15]
        let b00 = fused(a00, a11, -(a01 * a10)), b01 = fused(a00, a12, -(a02 * a10))
        let b02 = fused(a00, a13, -(a03 * a10)), b03 = fused(a01, a12, -(a02 * a11))
        let b04 = fused(a01, a13, -(a03 * a11)), b05 = fused(a02, a13, -(a03 * a12))
        let b06 = fused(a20, a31, -(a21 * a30)), b07 = fused(a20, a32, -(a22 * a30))
        let b08 = fused(a20, a33, -(a23 * a30)), b09 = fused(a21, a32, -(a22 * a31))
        let b10 = fused(a21, a33, -(a23 * a31)), b11 = fused(a22, a33, -(a23 * a32))
        // b00 * b11 - b01 * b10 + b02 * b09 + b03 * b08 - b04 * b07 + b05 * b06
        var det = fused(b05, b06, fused(-b04, b07, fused(b03, b08, sum(b00, b11, -b01, b10, b02, b09))))
        guard det != 0 else { return identity }
        det = 1.0 / det
        return [
            sum(a11, b11, -a12, b10, a13, b09) * det,
            sum(a02, b10, -a01, b11, -a03, b09) * det,
            sum(a31, b05, -a32, b04, a33, b03) * det,
            sum(a22, b04, -a21, b05, -a23, b03) * det,
            sum(a12, b08, -a10, b11, -a13, b07) * det,
            sum(a00, b11, -a02, b08, a03, b07) * det,
            sum(a32, b02, -a30, b05, -a33, b01) * det,
            sum(a20, b05, -a22, b02, a23, b01) * det,
            sum(a10, b10, -a11, b08, a13, b06) * det,
            sum(a01, b08, -a00, b10, -a03, b06) * det,
            sum(a30, b04, -a31, b02, a33, b00) * det,
            sum(a21, b02, -a20, b04, -a23, b00) * det,
            sum(a11, b07, -a10, b09, -a12, b06) * det,
            sum(a00, b09, -a01, b07, a02, b06) * det,
            sum(a31, b01, -a30, b03, -a32, b00) * det,
            sum(a20, b03, -a21, b01, a22, b00) * det,
        ]
    }
}
