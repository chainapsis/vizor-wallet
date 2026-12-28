//! Systematic Cauchy Reed-Solomon erasure coding. At most 256 data rows.
//! All data-bearing matrices stay in zeroizing buffers, including failed decodes.
use super::Error;
use std::collections::BTreeMap;
use zeroize::Zeroizing;

type Buffer = Zeroizing<Vec<u8>>;

// GF(2^16), primitive polynomial x^16 + x^12 + x^3 + x + 1.
// Avoid payload-indexed lookup tables.
fn mul(mut a: u16, mut b: u16) -> u16 {
    let mut result = 0;
    for _ in 0..16 {
        result ^= a & 0u16.wrapping_sub(b & 1);
        a = (a << 1) ^ (0x100b & 0u16.wrapping_sub(a >> 15));
        b >>= 1;
    }
    result
}

fn inverse(a: u16) -> u16 {
    debug_assert_ne!(a, 0);
    let mut r = a;
    for _ in 0..14 {
        r = mul(mul(r, r), a);
    }
    mul(r, r)
}

// Identity rows 0..k, followed by Cauchy rows k..2*k.
// Distinct row and column coordinates make each square minor invertible.
fn coefficient(row: usize, column: usize) -> u16 {
    inverse((row ^ column) as u16)
}

fn accumulate(dst: &mut [u8], src: &[u8], factor: u16) {
    for (to, from) in dst.chunks_exact_mut(2).zip(src.chunks_exact(2)) {
        let x = mul(u16::from_le_bytes([from[0], from[1]]), factor).to_le_bytes();
        to[0] ^= x[0];
        to[1] ^= x[1];
    }
}

pub(super) fn parity(data: &[u8], index: usize, out: &mut [u8]) {
    for (col, source) in data.chunks_exact(out.len()).enumerate() {
        accumulate(out, source, coefficient(index, col));
    }
}

/// Solve only for missing originals. The coefficient matrix depends exclusively
/// on public row numbers. The right hand side contains private message bytes.
pub(super) fn restore(
    rows: &BTreeMap<usize, Buffer>,
    k: usize,
    size: usize,
) -> Result<Buffer, Error> {
    let mut data = Zeroizing::new(vec![0; k * size]);
    let mut missing = Vec::new();
    for i in 0..k {
        if let Some(row) = rows.get(&i) {
            data[i * size..(i + 1) * size].copy_from_slice(row);
        } else {
            missing.push(i);
        }
    }
    let m = missing.len();
    if m == 0 {
        return Ok(data);
    }
    let mut matrix = Vec::with_capacity(m);
    let mut rhs = Vec::with_capacity(m);
    for (&i, repair) in rows.range(k..).take(m) {
        let mut residual = repair.clone();
        for (&j, source) in rows.range(..k) {
            accumulate(&mut residual, source, coefficient(i, j));
        }
        matrix.push(
            missing
                .iter()
                .map(|&j| coefficient(i, j))
                .collect::<Vec<_>>(),
        );
        rhs.push(residual);
    }
    if rhs.len() != m {
        return Err(Error::InvalidQrFrame);
    }
    // Cauchy leading minors are nonsingular. Eliminate below each pivot.
    for p in 0..m {
        let (head, tail) = matrix.split_at_mut(p + 1);
        let pivot = &head[p];
        if pivot[p] == 0 {
            return Err(Error::InvalidQrFrame);
        }
        let scale = inverse(pivot[p]);
        let (known, rest) = rhs.split_at_mut(p + 1);
        for (row, bytes) in tail.iter_mut().zip(rest) {
            let factor = mul(row[p], scale);
            for c in p + 1..m {
                row[c] ^= mul(pivot[c], factor);
            }
            accumulate(bytes, &known[p], factor);
        }
    }
    for p in (0..m).rev() {
        for j in p + 1..m {
            let i = missing[j] * size;
            accumulate(&mut rhs[p], &data[i..i + size], matrix[p][j]);
        }
        let i = missing[p] * size;
        accumulate(&mut data[i..i + size], &rhs[p], inverse(matrix[p][p]));
    }
    Ok(data)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row_for_index(data: &[u8], index: usize, k: usize, size: usize) -> Buffer {
        let mut row = Zeroizing::new(vec![0; size]);
        if index < k {
            row.copy_from_slice(&data[index * size..(index + 1) * size]);
        } else {
            parity(data, index, &mut row);
        }
        row
    }

    #[test]
    fn every_subset_of_four_distinct_rows_recovers() {
        let data: Vec<u8> = (0..104).collect();
        for mask in 0u32..256 {
            if mask.count_ones() != 4 {
                continue;
            }
            let mut rows = BTreeMap::new();
            for i in 0..8 {
                if mask & (1 << i) == 0 {
                    continue;
                }
                rows.insert(i, row_for_index(&data, i, 4, 26));
            }
            assert!(*restore(&rows, 4, 26).unwrap() == data);
        }
    }

    #[test]
    fn every_subset_of_one_and_two_rows_recovers() {
        for (k, size) in [(1usize, 2usize), (1, 18), (2, 2), (2, 14)] {
            let data: Vec<u8> = (0..k * size)
                .map(|i| ((i * 73 + 19) ^ (i >> 2)) as u8)
                .collect();
            for mask in 0u32..(1u32 << (2 * k)) {
                if mask.count_ones() as usize != k {
                    continue;
                }
                let mut rows = BTreeMap::new();
                for i in 0..(2 * k) {
                    if mask & (1 << i) != 0 {
                        rows.insert(i, row_for_index(&data, i, k, size));
                    }
                }
                assert_eq!(restore(&rows, k, size).unwrap().as_slice(), data.as_slice());
            }
        }
    }

    #[test]
    fn boundary_row_counts_recover_source_mixed_and_repair_only_subsets() {
        for k in [1usize, 2, 3, 16, 128, 256] {
            let size = if k <= 16 { 18 } else { 4 };
            let data: Vec<u8> = (0..k * size)
                .map(|i| ((i.wrapping_mul(131).wrapping_add(17)) ^ (i >> 5)) as u8)
                .collect();

            // 1. All-source rows 0..k.
            let all_source: BTreeMap<usize, Buffer> = (0..k)
                .map(|i| (i, row_for_index(&data, i, k, size)))
                .collect();
            assert_eq!(
                restore(&all_source, k, size).unwrap().as_slice(),
                data.as_slice(),
                "all-source failed at k={k}"
            );

            // 2. Repair-only subset k..2*k (inverts the full k x k Cauchy minor).
            let repair_only: BTreeMap<usize, Buffer> = (k..2 * k)
                .map(|i| (i, row_for_index(&data, i, k, size)))
                .collect();
            assert_eq!(
                restore(&repair_only, k, size).unwrap().as_slice(),
                data.as_slice(),
                "repair-only failed at k={k}"
            );

            // 3. Mixed subset: keep odd source rows, replace missing even sources with tail repairs.
            let mut mixed = BTreeMap::new();
            let mut missing_count = 0usize;
            for i in 0..k {
                if i % 2 == 1 {
                    mixed.insert(i, row_for_index(&data, i, k, size));
                } else {
                    missing_count += 1;
                }
            }
            for i in (2 * k - missing_count)..(2 * k) {
                mixed.insert(i, row_for_index(&data, i, k, size));
            }
            assert_eq!(mixed.len(), k);
            assert_eq!(
                restore(&mixed, k, size).unwrap().as_slice(),
                data.as_slice(),
                "mixed subset failed at k={k}"
            );

            // 4. Insufficient repair rows must fail closed with InvalidQrFrame.
            let mut short = repair_only;
            short.pop_last();
            assert!(
                matches!(restore(&short, k, size), Err(Error::InvalidQrFrame)),
                "insufficient rows accepted at k={k}"
            );
        }
    }
}
