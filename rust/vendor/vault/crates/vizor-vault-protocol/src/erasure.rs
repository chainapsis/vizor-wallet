//! Systematic Cauchy Reed-Solomon coding over GF(2^16).
//! Only public coordinates and field coefficients drive memory addresses.
use super::Error;
use zeroize::Zeroizing;

type Buffer = Zeroizing<Vec<u8>>;
const MAX_K: usize = crate::MAX_SIGNING_ROUND_REQUEST_SOURCE_PARTS as usize;
const GRID: usize = 2 * MAX_K;
const LEVELS: usize = GRID.ilog2() as usize;

// Primitive polynomial x^16 + x^12 + x^3 + x + 1.
const fn double(a: u16) -> u16 {
    (a << 1) ^ (0x100b & 0u16.wrapping_sub(a >> 15))
}

const fn mul(mut a: u16, mut b: u16) -> u16 {
    let mut result = 0;
    let mut i = 0;
    while i < 16 {
        result ^= a & 0u16.wrapping_sub(b & 1);
        a = double(a);
        b >>= 1;
        i += 1;
    }
    result
}

const fn inverse(a: u16) -> u16 {
    assert!(a != 0);
    let mut r = a;
    let mut i = 0;
    while i < 14 {
        r = mul(mul(r, r), a);
        i += 1;
    }
    mul(r, r)
}

// Direct single-row reference, also used when validating surplus packed shards.
pub(super) fn parity(data: &[u8], index: usize, out: &mut [u8]) {
    for (col, source) in data.chunks_exact(out.len()).enumerate() {
        let factor = inverse((index ^ col) as u16);
        for (to, from) in out
            .as_chunks_mut::<2>()
            .0
            .iter_mut()
            .zip(source.as_chunks::<2>().0)
        {
            let x = mul(u16::from_le_bytes(*from), factor);
            *to = (u16::from_le_bytes(*to) ^ x).to_le_bytes();
        }
    }
}

/// A binary linear map from 16 input bitplanes to 16 output bitplanes.
/// Each nibble selects one of 16 XOR sums of four planes. The *coefficient*
/// supplies every selector. The contents of the planes never select anything.
#[derive(Clone, Copy)]
struct Map([u16; 16]);

impl Map {
    const IDENTITY: Self = Self::new(1);
    const fn new(mut factor: u16) -> Self {
        let mut rows = [0; 16];
        let mut src = 0;
        while src < 16 {
            let mut dst = 0;
            while dst < 16 {
                rows[dst] |= ((factor >> dst) & 1) << src;
                dst += 1;
            }
            factor = double(factor);
            src += 1;
        }
        Self(rows)
    }
}

// Each word contains one bit from each of 128 symbols. Transpose eight 16x16
// squares in parallel; the lane permutation cancels on the second transpose.
type Planes = [u128; 16];
const TILE: usize = size_of::<Planes>();

fn transpose(words: &mut Planes) {
    macro_rules! exchange {
        ($shift:literal, $mask:literal) => {
            for pair in words.chunks_exact_mut(2 * $shift) {
                let (left, right) = pair.split_at_mut($shift);
                for (a, b) in left.iter_mut().zip(right) {
                    let t = ((*a >> $shift) ^ *b) & $mask;
                    *a ^= t << $shift;
                    *b ^= t;
                }
            }
        };
    }
    exchange!(8, 0x00ff00ff00ff00ff00ff00ff00ff00ff);
    exchange!(4, 0x0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f);
    exchange!(2, 0x33333333333333333333333333333333);
    exchange!(1, 0x55555555555555555555555555555555);
}

fn read_tile(src: &[u8], words: &mut Planes) {
    let (blocks, tail) = src.as_chunks::<16>();
    for (w, b) in words.iter_mut().zip(blocks) {
        *w = u128::from_le_bytes(*b);
    }
    if !tail.is_empty() {
        let mut last = 0;
        for &b in tail.iter().rev() {
            last = (last << 8) | u128::from(b);
        }
        words[blocks.len()] = last;
    }
    transpose(words);
}

fn write_tile(dst: &mut [u8], words: &mut Planes) {
    transpose(words);
    let (blocks, tail) = dst.as_chunks_mut::<16>();
    for (b, w) in blocks.iter_mut().zip(words.iter()) {
        *b = w.to_le_bytes();
    }
    if !tail.is_empty() {
        tail.copy_from_slice(&words[blocks.len()].to_le_bytes()[..tail.len()]);
    }
}

// A single zeroizing workspace is reused across all butterfly operations.
type Sums = [[u128; 16]; 4];

#[inline]
fn prepare(src: &Planes, sums: &mut Sums) {
    for (table, &[a, b, c, d]) in sums.iter_mut().zip(src.as_chunks::<4>().0) {
        let ab = a ^ b;
        let cd = c ^ d;
        *table = [
            0,
            a,
            b,
            ab,
            c,
            a ^ c,
            b ^ c,
            ab ^ c,
            d,
            a ^ d,
            b ^ d,
            ab ^ d,
            cd,
            a ^ cd,
            b ^ cd,
            ab ^ cd,
        ];
    }
}

#[inline]
fn apply<const ADD: bool>(dst: &mut Planes, map: &Map, sums: &Sums) {
    for (out, &row) in dst.iter_mut().zip(&map.0) {
        let mask = usize::from(row);
        let value = sums[0][mask & 15]
            ^ sums[1][(mask >> 4) & 15]
            ^ sums[2][(mask >> 8) & 15]
            ^ sums[3][mask >> 12];
        *out = if ADD { *out ^ value } else { value };
    }
}

#[inline]
fn scale(row: &mut Planes, map: &Map, sums: &mut Sums) {
    prepare(row, sums);
    apply::<false>(row, map, sums);
}

#[inline]
fn add(a: &mut Planes, b: &Planes) {
    for (x, y) in a.iter_mut().zip(b) {
        *x ^= *y;
    }
}

// s_i(x) = product(x + t, t < 2^i) is additive. The normalized basis
// q_i(x) = s_i(x) / s_i(2^i) satisfies q_i(x + 2^i) = q_i(x) + 1.
// At level i the butterfly coefficient is constant over each aligned pair
// of subspaces. All plans are public and independent of messages and keys.
struct Plans {
    butterfly: [Map; GRID],
    weight: [Map; GRID],
    unweight: [Map; GRID],
    derivative: [u16; LEVELS],
}

const fn space(mut x: u16, level: usize, basis: &[u16; LEVELS]) -> u16 {
    let mut j = 0;
    while j < level {
        x = mul(x, x ^ basis[j]);
        j += 1;
    }
    x
}

static PLANS: Plans = {
    let mut p = Plans {
        butterfly: [Map::IDENTITY; GRID],
        weight: [Map::IDENTITY; GRID],
        unweight: [Map::IDENTITY; GRID],
        derivative: [1; LEVELS],
    };
    let mut basis = [0; LEVELS];
    let mut derivative = 1;
    let mut weights = [1; GRID];
    let mut i = 0;
    while i < LEVELS {
        let bit = 1 << i;
        basis[i] = space(bit as u16, i, &basis);
        let normal = inverse(basis[i]);
        let d = mul(derivative, normal);
        p.derivative[i] = d;
        let mut base = 0;
        while base < GRID {
            p.butterfly[base + bit] = Map::new(mul(space(base as u16, i, &basis), normal));
            base += 2 * bit;
        }
        let mut j = 0;
        while j < bit {
            let w = mul(weights[j], d);
            weights[bit + j] = w;
            p.weight[bit + j] = Map::new(w);
            p.unweight[bit + j] = Map::new(inverse(w));
            j += 1;
        }
        derivative = mul(derivative, basis[i]);
        i += 1;
    }
    p
};

// One bit per aligned subtree, in binary heap order. Leaves are at
// GRID + i. A butterfly only needs to know whether a subtree is empty.
struct Support([u64; (2 * GRID).div_ceil(64)]);

impl Support {
    fn new(indices: impl IntoIterator<Item = usize>) -> Self {
        let mut bits = Self([0; (2 * GRID).div_ceil(64)]);
        for i in indices {
            let mut node = GRID + i;
            while node != 0 {
                let word = &mut bits.0[node / 64];
                let mask = 1 << (node % 64);
                if *word & mask != 0 {
                    break;
                }
                *word |= mask;
                node >>= 1;
            }
        }
        bits
    }

    fn contains_subtree(&self, start: usize, width: usize) -> bool {
        debug_assert!(width.is_power_of_two() && start.is_multiple_of(width));
        let node = (GRID + start) >> width.trailing_zeros();
        self.0[node / 64] & (1 << (node % 64)) != 0
    }
}

fn butterflies<const INVERSE: bool>(
    grid: &mut [Planes],
    offset: usize,
    half: usize,
    support: &Support,
    sums: &mut Sums,
) {
    for (group, block) in grid.chunks_exact_mut(2 * half).enumerate() {
        let start = offset + group * 2 * half;
        let mid = start + half;
        let left = support.contains_subtree(start, half);
        let right = support.contains_subtree(mid, half);
        if !left && !right {
            continue;
        }
        let (low, high) = block.split_at_mut(half);
        let map = &PLANS.butterfly[mid];
        for (a, b) in low.iter_mut().zip(high) {
            if INVERSE && left {
                if right {
                    add(b, a);
                } else {
                    *b = *a;
                }
            }
            if start != 0 {
                prepare(b, sums);
                apply::<true>(a, map, sums);
            }
            if !INVERSE && right {
                add(b, a);
            }
        }
    }
}

fn transform<const INVERSE: bool>(
    grid: &mut [Planes],
    offset: usize,
    support: &Support,
    sums: &mut Sums,
) {
    let levels = grid.len().ilog2();
    for i in 0..levels {
        let level = if INVERSE { i } else { levels - 1 - i };
        butterflies::<INVERSE>(grid, offset, 1 << level, support, sums);
    }
}

// Input coefficients have already been scaled by the product of the set-bit
// derivatives. Differentiation deletes one bit, so it becomes a sum of XORs
// followed by the inverse weight. Lower rows are consumed first.
fn differentiate(grid: &mut [Planes], sums: &mut Sums) {
    let n = grid.len();
    for index in 0..n {
        let (done, future) = grid.split_at_mut(index + 1);
        let row = &mut done[index];
        row.fill(0);
        let mut bits = n - 1 - index;
        while bits != 0 {
            let bit = bits & bits.wrapping_neg();
            add(row, &future[bit - 1]);
            bits ^= bit;
        }
        if index >= 2 {
            scale(row, &PLANS.unweight[index], sums);
        }
    }
}

/// Split the evaluation grid into two cosets of size H = 2^h. Let A, B be
/// their separate interpolants in the same polynomial basis. Then the global
/// interpolant is A + q_h (A + B). On a zero sample its derivative is exactly
/// the Cauchy sum, since the full grid polynomial has constant derivative.
/// On the left that derivative reduces to A' + q_h' B and on the right to
/// B' + q_h' A. Encoding has B = 0, and needs no derivative at all for k = H.
/// Both output maps share one set of plane sums per input coefficient.
fn encode_tile(grid: &mut [Planes], k: usize, input: &Support, output: &Support, sums: &mut Sums) {
    let h = grid.len() / 2;
    let (low, high) = grid.split_at_mut(h);
    transform::<true>(low, 0, input, sums);
    for (index, (a, b)) in low.iter_mut().zip(high.iter_mut()).enumerate() {
        prepare(a, sums);
        apply::<false>(b, &PLANS.weight[h], sums);
        if k < h && index >= 2 {
            apply::<false>(a, &PLANS.weight[index], sums);
        }
    }
    if k < h {
        differentiate(low, sums);
        transform::<false>(low, 0, output, sums);
    }
    transform::<false>(high, h, output, sums);
}

// Reserve before touching a cycle so allocation failure cannot leave it
// half-transformed. No full-size grid or coefficient table lives on the stack.
fn filled<T: Copy>(len: usize, value: T) -> Result<Vec<T>, Error> {
    let mut buffer = Vec::new();
    buffer
        .try_reserve_exact(len)
        .map_err(|_| Error::ResourceLimit)?;
    buffer.resize(len, value);
    Ok(buffer)
}

fn scratch(rows: usize) -> Result<Zeroizing<Vec<Planes>>, Error> {
    if rows > GRID {
        return Err(Error::ResourceLimit);
    }
    filled(rows, [0; 16]).map(Zeroizing::new)
}

/// The full repair cycle is an invertible Cauchy minor. Read every input
/// row of a tile before overwriting its columns. No second cycle is retained.
pub(super) fn switch_cycle(data: &mut [u8], size: usize, to_repairs: bool) -> Result<(), Error> {
    let k = data.len() / size;
    if !to_repairs {
        let mut indices = filled(2 * k, 0)?;
        for (i, id) in indices.iter_mut().enumerate() {
            *id = i;
        }
        let (originals, repairs) = indices.split_at(k);
        return recover(data, size, repairs, originals, repairs);
    }
    encode(data, size, k)
}

// Do not keep the encode workspace live on the recovery call stack.
#[inline(never)]
fn encode(data: &mut [u8], size: usize, k: usize) -> Result<(), Error> {
    let mut grid = scratch((2 * k).next_power_of_two())?;
    let mut sums = Zeroizing::new([[0; 16]; 4]);
    let input = Support::new(0..k);
    let requested = Support::new(k..2 * k);
    for start in (0..size).step_by(TILE) {
        let end = (start + TILE).min(size);
        grid[..k.next_power_of_two()].fill([0; 16]);
        for (row, src) in grid.iter_mut().zip(data.chunks_exact(size)) {
            read_tile(&src[start..end], row);
        }
        encode_tile(&mut grid, k, &input, &requested, &mut sums);
        for (row, dst) in grid[k..].iter_mut().zip(data.chunks_exact_mut(size)) {
            write_tile(&mut dst[start..end], row);
        }
    }
    Ok(())
}

// Only differences of public coordinates are logged. log[0] = 0 omits
// self-factors in products. Split exponentiation keeps the tables small.
const LOG: [i32; GRID] = {
    let mut log = [0; GRID];
    let mut a = 1;
    let mut i = 0;
    while i < 65535 {
        if (a as usize) < GRID {
            log[a as usize] = i;
        }
        a = double(a);
        i += 1;
    }
    log
};
const EXP: [[u16; 256]; 2] = {
    let mut exp = [[1; 256]; 2];
    let mut step = 2;
    let mut i = 0;
    while i < 8 {
        step = mul(step, step);
        i += 1;
    }
    i = 1;
    while i < 256 {
        exp[0][i] = double(exp[0][i - 1]);
        exp[1][i] = mul(exp[1][i - 1], step);
        i += 1;
    }
    exp
};

fn weight(index: usize, numerator: &[usize], denominator: &[usize], factor: u16) -> Map {
    let logs = |set: &[usize]| set.iter().map(|j| LOG[index ^ j]).sum::<i32>();
    let power = (logs(numerator) - logs(denominator)).rem_euclid(65535) as usize;
    Map::new(mul(factor, mul(EXP[0][power & 255], EXP[1][power >> 8])))
}

/// Store at most k received rows in one zeroizing allocation. The index is
/// one-based so an empty session needs neither an allocation nor a sentinel fill.
#[derive(Default)]
pub(super) struct Rows {
    slots: Slots,
    used: usize,
    data: Buffer,
}

struct Slots([u16; GRID]);
impl Default for Slots {
    fn default() -> Self {
        Self([0; GRID])
    }
}

impl Rows {
    pub(super) fn len(&self) -> usize {
        self.used
    }

    pub(super) fn contains(&self, id: usize) -> bool {
        self.slots.0[id] != 0
    }

    pub(super) fn get(&self, id: usize, size: usize) -> Option<&[u8]> {
        let slot = self.slots.0[id].checked_sub(1)? as usize;
        Some(&self.data[slot * size..(slot + 1) * size])
    }

    pub(super) fn insert(&mut self, id: usize, bytes: &[u8], k: usize) -> Result<(), Error> {
        if self.used == 0 {
            self.data
                .try_reserve_exact(k * bytes.len())
                .map_err(|_| Error::ResourceLimit)?;
        }
        self.data.extend_from_slice(bytes);
        self.used += 1;
        self.slots.0[id] = self.used as u16;
        Ok(())
    }

    pub(super) fn restore(&mut self, k: usize, size: usize) -> Result<Buffer, Error> {
        if self.used != k {
            return Err(Error::InvalidQrFrame);
        }
        if self.slots.0[..k]
            .iter()
            .enumerate()
            .all(|(i, &slot)| slot as usize == i + 1)
        {
            return Ok(std::mem::take(&mut self.data));
        }
        let mut indices = filled(3 * k, 0)?;
        let (ids, rest) = indices.split_at_mut(k);
        let (missing, repairs) = rest.split_at_mut(k);
        let mut m = 0;
        let mut r = 0;
        for (id, &slot) in self.slots.0[..2 * k].iter().enumerate() {
            if slot != 0 {
                ids[slot as usize - 1] = id;
                if id >= k {
                    repairs[r] = id;
                    r += 1;
                }
            } else if id < k {
                missing[m] = id;
                m += 1;
            }
        }
        if r != m {
            return Err(Error::InvalidQrFrame);
        }
        // Put originals in their final slots. Each hole takes one repair;
        // the tile transform will overwrite that slot after reading all inputs.
        let mut data = std::mem::take(&mut self.data);
        let mut next = 0;
        for dst in 0..k {
            let id = if self.contains(dst) {
                dst
            } else {
                next += 1;
                repairs[next - 1]
            };
            let src = self.slots.0[id] as usize - 1;
            if src != dst {
                let (head, tail) = data.split_at_mut(src * size);
                head[dst * size..(dst + 1) * size].swap_with_slice(&mut tail[..size]);
                self.slots.0[ids[dst]] = src as u16 + 1;
                self.slots.0[id] = dst as u16 + 1;
                ids.swap(dst, src);
            }
        }
        if m != 0 {
            recover(&mut data, size, ids, &missing[..m], &repairs[..m])?;
        }
        Ok(data)
    }
}

/// Write f(x) = sum_j data[j]/(x+j). Its residues are originals, and
/// its values at repair coordinates are the transmitted parity. Multiplying
/// by product(x+missing)/product(x+repair) moves the poles to the received
/// coordinates. The new residues and final inverse scaling are both public
/// diagonal maps. One off-support Cauchy product recovers every lost row.
fn recover(
    data: &mut [u8],
    size: usize,
    ids: &[usize],
    missing: &[usize],
    repairs: &[usize],
) -> Result<(), Error> {
    let h = ids.len().next_power_of_two();
    // Repair coordinates are sorted. When every repair lies in the low
    // coset, the high interpolant vanishes and needs no storage.
    let n = (repairs.last().ok_or(Error::InvalidQrFrame)? + 1).next_power_of_two();
    let mut grid = scratch(n)?;
    let input = Support::new(ids.iter().copied());
    let output = Support::new(missing.iter().copied());
    let d = PLANS.derivative[h.ilog2() as usize];
    let mut maps = filled(n, Map::IDENTITY)?;
    for &i in ids {
        // Fold q_h' into the high-coset input weights before interpolation.
        maps[i] = weight(i, missing, repairs, if i >= h { d } else { 1 });
    }
    for &i in missing {
        maps[i] = weight(i, repairs, missing, 1);
    }
    let mut sums = Zeroizing::new([[0; 16]; 4]);
    for start in (0..size).step_by(TILE) {
        let end = (start + TILE).min(size);
        grid.fill([0; 16]);
        for (&i, src) in ids.iter().zip(data.chunks_exact(size)) {
            let row = &mut grid[i];
            read_tile(&src[start..end], row);
            scale(row, &maps[i], &mut sums);
        }
        // Recovery asks for left-coset values only. Neither the derivative
        // of the high polynomial nor its forward transform can contribute.
        let (low, high) = grid.split_at_mut(h);
        let has_low = input.contains_subtree(0, h);
        let has_high = !high.is_empty();
        if has_low {
            transform::<true>(low, 0, &input, &mut sums);
            for (a, map) in low.iter_mut().zip(&PLANS.weight).skip(2) {
                scale(a, map, &mut sums);
            }
            differentiate(low, &mut sums);
        }
        if has_high {
            transform::<true>(high, h, &input, &mut sums);
            for (a, b) in low.iter_mut().zip(high) {
                add(a, b);
            }
        }
        transform::<false>(low, 0, &output, &mut sums);
        for &i in missing {
            let row = &mut grid[i];
            scale(row, &maps[i], &mut sums);
            write_tile(&mut data[i * size + start..i * size + end], row);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    fn restore(rows: &BTreeMap<usize, Buffer>, k: usize, size: usize) -> Result<Buffer, Error> {
        let mut received = Rows::default();
        for (&index, bytes) in rows {
            received.insert(index, bytes, k)?;
        }
        received.restore(k, size)
    }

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
    fn maximum_grid_round_trip_fits_a_mobile_worker_stack() {
        std::thread::Builder::new()
            .stack_size(512 * 1024)
            .spawn(|| {
                let size = TILE + 2;
                let data: Vec<u8> = (0..MAX_K * size).map(|i| (i ^ (i >> 8)) as u8).collect();
                let mut cycle = data.clone();
                switch_cycle(&mut cycle, size, true).unwrap();
                let mut received = Rows::default();
                for (i, row) in cycle.chunks_exact(size).enumerate() {
                    received.insert(MAX_K + i, row, MAX_K).unwrap();
                }
                assert_eq!(*received.restore(MAX_K, size).unwrap(), data);
                switch_cycle(&mut cycle, size, false).unwrap();
                assert_eq!(cycle, data);
            })
            .unwrap()
            .join()
            .unwrap();
    }

    #[test]
    fn scratch_is_bounded_and_recovery_can_use_only_the_low_coset() {
        for rows in [128, 256, GRID] {
            let storage = scratch(rows).unwrap();
            assert_eq!(storage.len(), rows);
            assert_eq!(storage.capacity(), rows);
        }
        assert!(matches!(scratch(GRID + 1), Err(Error::ResourceLimit)));
        let (k, size) = (65, 18);
        let data: Vec<u8> = (0..k * size).map(|i| i as u8).collect();
        let mut rows = Rows::default();
        for id in 1..=k {
            rows.insert(id, &row_for_index(&data, id, k, size), k)
                .unwrap();
        }
        assert_eq!(*rows.restore(k, size).unwrap(), data);
    }

    #[test]
    fn fft_matches_scalar_rows_across_tiles_and_unordered_mixed_losses() {
        for (k, size) in [
            (3, 2),
            (15, 126),
            (32, 128),
            (65, 130),
            (160, 190),
            (256, 386),
        ] {
            let data = Zeroizing::new(
                (0..k * size)
                    .map(|i: usize| ((i * 73 + 11) ^ (i >> 4)) as u8)
                    .collect::<Vec<_>>(),
            );
            let mut encoded = data.clone();
            switch_cycle(&mut encoded, size, true).unwrap();
            for index in [k, k + k / 2, 2 * k - 1] {
                let reference = row_for_index(&data, index, k, size);
                assert_eq!(
                    &encoded[(index - k) * size..(index - k + 1) * size],
                    reference.as_slice()
                );
            }
            let mut rows = Rows::default();
            for i in (0..k).rev() {
                let offset = i * size;
                if i % 3 == 0 {
                    rows.insert(i, &data[offset..offset + size], k).unwrap();
                } else {
                    rows.insert(k + i, &encoded[offset..offset + size], k)
                        .unwrap();
                }
            }
            assert_eq!(rows.restore(k, size).unwrap().as_slice(), data.as_slice());
            switch_cycle(&mut encoded, size, false).unwrap();
            assert_eq!(encoded.as_slice(), data.as_slice());
        }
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
