use super::{MAX_CONFIRMATION_ATTEMPTS, VaultError, WORD_COUNT, english_word};
use subtle::ConstantTimeEq;
use zeroize::{Zeroize, Zeroizing};

pub const BACKUP_QUIZ_OPTIONS: usize = 5;
const DISTRACTORS: usize = BACKUP_QUIZ_OPTIONS - 1;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum BackupQuizOutcome {
    Started = 0,
    Advanced = 1,
    Retry = 2,
    Exhausted = 3,
    Complete = 4,
    Resumed = 5,
}

/// Available only for the exact Rust creation draft. All words stay native.
pub struct BackupQuizSnapshot {
    pub outcome: BackupQuizOutcome,
    pub index: u8,
    pub remaining: u8,
    pub generation: u64,
    pub options: Zeroizing<[u16; BACKUP_QUIZ_OPTIONS]>,
}

// No answer position is kept: a choice is checked against the draft's own word.
struct Challenge {
    index: u8,
    remaining: u8,
}

#[derive(Default)]
enum Phase {
    #[default]
    Words,
    Choosing(Challenge),
    Exhausted,
    Complete,
    Unavailable,
}

#[derive(Default)]
pub(super) struct BackupQuiz {
    phase: Phase,
    generation: u64,
    // Four distractors per issued position for this exact draft, including Show again.
    // Drawing new distractors would disclose the answer by set intersection.
    // The bank never stores the correct word for its position.
    distractors: Box<[Option<Zeroizing<[u16; DISTRACTORS]>>; WORD_COUNT]>,
    // Only the active question keeps its answer, in the displayed order.
    // Stable allocations prevent draft moves from leaving inline option copies.
    // Both owners erase their indices in place before releasing their boxes.
    shown: Box<Zeroizing<[u16; BACKUP_QUIZ_OPTIONS]>>,
}

impl BackupQuiz {
    pub(super) fn begin(
        &mut self,
        words: &[u16; WORD_COUNT],
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        if !matches!(self.phase, Phase::Words) {
            return Err(VaultError::InvalidConfirmation);
        }
        self.issue(
            words[0],
            0,
            MAX_CONFIRMATION_ATTEMPTS,
            BackupQuizOutcome::Started,
            &mut draw,
        )
    }

    pub(super) fn return_to_words(&mut self) -> Result<(), VaultError> {
        if !matches!(self.phase, Phase::Exhausted) {
            return Err(VaultError::InvalidConfirmation);
        }
        self.generation = self
            .generation
            .checked_add(1)
            .ok_or(VaultError::InvalidConfirmation)?;
        self.phase = Phase::Words;
        Ok(())
    }

    /// Synthetic memory observers only: the live boxed distractor bank as raw bytes.
    #[cfg(any(test, feature = "test-authorization"))]
    pub(super) fn bank_region_for_test(&self) -> (*const u8, usize) {
        (
            std::ptr::from_ref(&*self.distractors).cast::<u8>(),
            std::mem::size_of_val(&*self.distractors),
        )
    }

    pub(super) fn verified(&self) -> bool {
        matches!(self.phase, Phase::Complete)
    }

    pub(super) fn choose(
        &mut self,
        words: &[u16; WORD_COUNT],
        generation: u64,
        position: u8,
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        let Phase::Choosing(current) = &self.phase else {
            return Err(VaultError::InvalidConfirmation);
        };
        if generation != self.generation || usize::from(position) >= BACKUP_QUIZ_OPTIONS {
            return Err(VaultError::InvalidConfirmation);
        }
        let index = current.index;
        let remaining = current.remaining;
        let matched =
            bool::from(self.shown[usize::from(position)].ct_eq(&words[usize::from(index)]));
        if matched && usize::from(index) + 1 == WORD_COUNT {
            return self.terminal(BackupQuizOutcome::Complete, index, remaining);
        }
        if !matched && remaining == 1 {
            return self.terminal(BackupQuizOutcome::Exhausted, index, 0);
        }
        if matched {
            self.issue(
                words[usize::from(index) + 1],
                index + 1,
                remaining,
                BackupQuizOutcome::Advanced,
                &mut draw,
            )
        } else {
            // A retry consumes the old generation but keeps every option in place.
            self.publish_shown(index, remaining - 1, BackupQuizOutcome::Retry)
        }
    }

    pub(super) fn resume(
        &mut self,
        words: &[u16; WORD_COUNT],
        generation: u64,
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        let Phase::Choosing(current) = &self.phase else {
            return Err(VaultError::InvalidConfirmation);
        };
        if generation != self.generation {
            return Err(VaultError::InvalidConfirmation);
        }
        let (index, remaining) = (current.index, current.remaining);
        self.issue(
            words[usize::from(index)],
            index,
            remaining,
            BackupQuizOutcome::Resumed,
            &mut draw,
        )
    }

    fn issue(
        &mut self,
        word: u16,
        index: u8,
        remaining: u8,
        outcome: BackupQuizOutcome,
        draw: &mut impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        // Never accept the old choice after a random-source or generation failure.
        self.phase = Phase::Unavailable;
        self.shown.zeroize();
        let cached = &mut self.distractors[usize::from(index)];
        if cached.is_none() {
            let set = cached.insert(Zeroizing::new([0; DISTRACTORS]));
            if let Err(error) = fill_distractors(word, set, draw) {
                *cached = None;
                return Err(error);
            }
        }
        let set = cached.as_ref().ok_or(VaultError::InvalidConfirmation)?;
        self.shown[0] = word;
        self.shown[1..].copy_from_slice(&**set);
        if let Err(error) = shuffle(&mut self.shown, draw) {
            self.shown.zeroize();
            *cached = None;
            return Err(error);
        }
        self.publish_shown(index, remaining, outcome)
    }

    fn publish_shown(
        &mut self,
        index: u8,
        remaining: u8,
        outcome: BackupQuizOutcome,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        let Some(generation) = self.generation.checked_add(1) else {
            self.phase = Phase::Unavailable;
            self.shown.zeroize();
            return Err(VaultError::InvalidConfirmation);
        };
        let snapshot = BackupQuizSnapshot {
            outcome,
            index,
            remaining,
            generation,
            options: Zeroizing::new(**self.shown),
        };
        self.generation = generation;
        self.phase = Phase::Choosing(Challenge { index, remaining });
        Ok(snapshot)
    }

    fn terminal(
        &mut self,
        outcome: BackupQuizOutcome,
        index: u8,
        remaining: u8,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.phase = Phase::Unavailable;
        self.shown.zeroize();
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(VaultError::InvalidConfirmation)?;
        self.generation = generation;
        self.phase = if outcome == BackupQuizOutcome::Complete {
            self.distractors.iter_mut().for_each(|entry| *entry = None);
            Phase::Complete
        } else {
            Phase::Exhausted
        };
        Ok(BackupQuizSnapshot {
            outcome,
            index,
            remaining,
            generation,
            options: Zeroizing::new([0; BACKUP_QUIZ_OPTIONS]),
        })
    }
}

fn fill_distractors(
    word: u16,
    options: &mut [u16; DISTRACTORS],
    draw: &mut impl FnMut() -> Result<u16, VaultError>,
) -> Result<(), VaultError> {
    let initial = |index| english_word(index).map(|word| word.as_bytes()[0]);
    // Used first letters include the answer's; erase them with the samples.
    let mut initials = Zeroizing::new([0u8; 26]);
    let mut sample = Zeroizing::new(0u16);
    let first = initial(word).ok_or(VaultError::InvalidConfirmation)?;
    initials[usize::from(first - b'a')] = 1;
    let mut filled = 0;
    for _ in 0..512 {
        *sample = draw()? & 2047;
        let letter = initial(*sample).expect("bounded English dictionary index");
        let used = &mut initials[usize::from(letter - b'a')];
        if *used == 0 {
            options[filled] = *sample;
            *used = 1;
            filled += 1;
            if filled == DISTRACTORS {
                break;
            }
        }
    }
    if filled != DISTRACTORS {
        return Err(VaultError::EntropyUnavailable);
    }
    Ok(())
}

fn shuffle(
    options: &mut [u16; BACKUP_QUIZ_OPTIONS],
    draw: &mut impl FnMut() -> Result<u16, VaultError>,
) -> Result<(), VaultError> {
    // The sample and swap index reveal where the answer moved.
    let mut scratch = Zeroizing::new([0u32; 2]);
    for end in (1..BACKUP_QUIZ_OPTIONS).rev() {
        let bound = (end + 1) as u32;
        let limit = (u32::from(u16::MAX) + 1) / bound * bound;
        let mut chosen = false;
        for _ in 0..16 {
            scratch[0] = u32::from(draw()?);
            if scratch[0] < limit {
                scratch[1] = scratch[0] % bound;
                chosen = true;
                break;
            }
        }
        if !chosen {
            return Err(VaultError::EntropyUnavailable);
        }
        options.swap(end, scratch[1] as usize);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const WORDS: [u16; WORD_COUNT] = [0; WORD_COUNT];

    fn draw() -> Result<u16, VaultError> {
        let mut bytes = [0; 2];
        getrandom::fill(&mut bytes).map_err(|_| VaultError::EntropyUnavailable)?;
        Ok(u16::from_be_bytes(bytes))
    }

    fn correct(snapshot: &BackupQuizSnapshot) -> u8 {
        snapshot
            .options
            .iter()
            .position(|option| *option == WORDS[usize::from(snapshot.index)])
            .unwrap() as u8
    }

    #[test]
    fn each_correct_word_is_required_and_replay_cannot_advance() {
        let mut q = BackupQuiz::default();
        let mut c = q.begin(&WORDS, draw).unwrap();
        for index in 0..WORD_COUNT {
            assert_eq!(usize::from(c.index), index);
            assert!(!q.verified());
            assert!(q.begin(&WORDS, draw).is_err());
            assert!(q.choose(&WORDS, c.generation, 5, draw).is_err());
            let previous = c.generation;
            c = q.choose(&WORDS, previous, correct(&c), draw).unwrap();
            assert!(q.choose(&WORDS, previous, 0, draw).is_err());
        }
        assert_eq!(c.outcome, BackupQuizOutcome::Complete);
        assert!(q.verified());
        assert!(q.return_to_words().is_err());
    }

    #[test]
    fn misses_carry_forward_and_exhaustion_requires_explicit_return() {
        let mut q = BackupQuiz::default();
        let start = q.begin(&WORDS, draw).unwrap();
        let mut c = q
            .choose(&WORDS, start.generation, (correct(&start) + 1) % 5, draw)
            .unwrap();
        assert_eq!(c.outcome, BackupQuizOutcome::Retry);
        assert_eq!(c.index, 0);
        assert_eq!(c.remaining, 2);
        let letters = c
            .options
            .iter()
            .map(|word| english_word(*word).unwrap().as_bytes()[0])
            .collect::<std::collections::BTreeSet<_>>();
        assert_eq!(letters.len(), 5);
        assert_eq!(
            c.options
                .iter()
                .filter(|word| start.options.contains(word))
                .count(),
            5
        );
        c = q.choose(&WORDS, c.generation, correct(&c), draw).unwrap();
        assert_eq!(c.index, 1);
        assert_eq!(c.remaining, 2);
        for left in [1, 0] {
            c = q
                .choose(&WORDS, c.generation, (correct(&c) + 1) % 5, draw)
                .unwrap();
            assert_eq!(c.remaining, left);
            assert_eq!(c.index, 1);
        }
        assert_eq!(c.outcome, BackupQuizOutcome::Exhausted);
        assert!(q.choose(&WORDS, c.generation, 0, draw).is_err());
        assert!(q.begin(&WORDS, draw).is_err());
        q.return_to_words().unwrap();
        let restarted = q.begin(&WORDS, draw).unwrap();
        assert_eq!((restarted.index, restarted.remaining), (0, 3));
        assert!(restarted.generation > c.generation);
        assert!(
            restarted
                .options
                .iter()
                .all(|word| start.options.contains(word))
        );
    }

    #[test]
    fn retry_preserves_positions_without_drawing_or_reusing_a_generation() {
        let mut q = BackupQuiz::default();
        let first = q.begin(&WORDS, draw).unwrap();
        let mut generation = first.generation;
        for offset in 1..=2 {
            let wrong = (correct(&first) + offset) % 5;
            let retry = q
                .choose(&WORDS, generation, wrong, || {
                    panic!("unexpected retry draw")
                })
                .unwrap();
            assert_eq!(retry.outcome, BackupQuizOutcome::Retry);
            assert_eq!((retry.index, retry.remaining), (0, 3 - offset));
            assert!(retry.options == first.options);
            assert_eq!(retry.generation, generation + 1);
            assert!(q.choose(&WORDS, generation, wrong, draw).is_err());
            generation = retry.generation;
        }
    }

    #[test]
    fn retry_generation_overflow_retires_the_active_options() {
        let mut q = BackupQuiz::default();
        let first = q.begin(&WORDS, draw).unwrap();
        q.generation = u64::MAX;
        let wrong = (correct(&first) + 1) % 5;
        assert!(q.choose(&WORDS, u64::MAX, wrong, draw).is_err());
        assert!(matches!(q.phase, Phase::Unavailable));
        assert!(q.shown.iter().all(|word| *word == 0));
    }

    #[test]
    fn retry_and_resume_keep_the_same_choices_without_refunding_attempts() {
        let mut q = BackupQuiz::default();
        let first = q.begin(&WORDS, draw).unwrap();
        let retry = q
            .choose(&WORDS, first.generation, (correct(&first) + 1) % 5, draw)
            .unwrap();
        let expected = first
            .options
            .iter()
            .copied()
            .collect::<std::collections::BTreeSet<_>>();
        let mut current = retry;
        let mut answer_slots = std::collections::BTreeSet::new();
        for _ in 0..64 {
            assert_eq!(
                current
                    .options
                    .iter()
                    .copied()
                    .collect::<std::collections::BTreeSet<_>>(),
                expected
            );
            assert_eq!((current.index, current.remaining), (0, 2));
            answer_slots.insert(correct(&current));
            let old = current.generation;
            current = q.resume(&WORDS, old, draw).unwrap();
            assert_eq!(current.outcome, BackupQuizOutcome::Resumed);
            assert!(q.choose(&WORDS, old, 0, draw).is_err());
            assert!(q.resume(&WORDS, old, draw).is_err());
        }
        assert!(answer_slots.len() > 1);
        let next = q
            .choose(&WORDS, current.generation, correct(&current), draw)
            .unwrap();
        assert_eq!((next.index, next.remaining), (1, 2));
    }

    #[test]
    fn cached_quiz_positions_do_not_retain_phrase_answers() {
        // Explicit public all-zero entropy phrase, including its checksum word.
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        words[23] = 102;
        let mut quiz = BackupQuiz::default();
        let mut shown = quiz.begin(&words, draw).unwrap();
        for index in 0..WORD_COUNT - 1 {
            assert_eq!(usize::from(shown.index), index);
            let answer = shown
                .options
                .iter()
                .position(|option| *option == words[index])
                .expect("public answer is available") as u8;
            shown = quiz.choose(&words, shown.generation, answer, draw).unwrap();
        }
        assert_eq!(usize::from(shown.index), WORD_COUNT - 1);
        assert!(!quiz.verified());
        assert!(shown.options.contains(&words[WORD_COUNT - 1]));
        let retained_answers = quiz
            .distractors
            .iter()
            .zip(words.iter())
            .filter(|(entry, answer)| {
                entry
                    .as_ref()
                    .is_some_and(|options| options.contains(answer))
            })
            .count();
        assert_eq!(
            retained_answers, 0,
            "cached quiz positions retained correct phrase answers"
        );
        let answer = shown
            .options
            .iter()
            .position(|option| *option == words[WORD_COUNT - 1])
            .unwrap() as u8;
        let complete = quiz.choose(&words, shown.generation, answer, draw).unwrap();
        assert_eq!(complete.outcome, BackupQuizOutcome::Complete);
        assert!(quiz.verified());
        assert!(quiz.distractors.iter().all(Option::is_none));
        assert!(quiz.shown.iter().all(|word| *word == 0));
    }

    #[test]
    fn active_set_follows_the_displayed_order_without_a_fixed_answer_slot() {
        let mut q = BackupQuiz::default();
        let mut c = q.begin(&WORDS, draw).unwrap();
        let mut answer_slots = std::collections::BTreeSet::new();
        for _ in 0..WORD_COUNT {
            assert_eq!(**q.shown, *c.options);
            answer_slots.insert(correct(&c));
            c = q.choose(&WORDS, c.generation, correct(&c), draw).unwrap();
        }
        assert_eq!(c.outcome, BackupQuizOutcome::Complete);
        assert!(answer_slots.len() > 1);
    }

    #[test]
    fn resume_cannot_restart_a_terminal_or_failed_challenge() {
        let mut q = BackupQuiz::default();
        let mut current = q.begin(&WORDS, draw).unwrap();
        for _ in 0..MAX_CONFIRMATION_ATTEMPTS {
            current = q
                .choose(
                    &WORDS,
                    current.generation,
                    (correct(&current) + 1) % 5,
                    draw,
                )
                .unwrap();
        }
        assert_eq!(current.outcome, BackupQuizOutcome::Exhausted);
        assert!(q.shown.iter().all(|word| *word == 0));
        assert!(q.resume(&WORDS, current.generation, draw).is_err());
        q.return_to_words().unwrap();
        let current = q.begin(&WORDS, draw).unwrap();
        assert!(
            q.resume(&WORDS, current.generation, || Err(
                VaultError::EntropyUnavailable
            ))
            .is_err()
        );
        assert!(q.shown.iter().all(|word| *word == 0));
        assert!(q.resume(&WORDS, current.generation, draw).is_err());
    }

    #[test]
    fn generation_failure_erases_the_active_set() {
        for terminal in [false, true] {
            let mut q = BackupQuiz::default();
            q.begin(&WORDS, draw).unwrap();
            q.generation = u64::MAX;
            let result = if terminal {
                q.terminal(BackupQuizOutcome::Complete, 23, 3)
            } else {
                q.resume(&WORDS, u64::MAX, draw)
            };
            assert!(result.is_err());
            assert!(q.shown.iter().all(|word| *word == 0));
            assert!(matches!(q.phase, Phase::Unavailable));
        }
    }

    #[test]
    fn moving_the_quiz_keeps_option_owners_outside_its_inline_slot() {
        let mut q = BackupQuiz::default();
        q.begin(&WORDS, draw).unwrap();
        let inline = std::ptr::from_ref(&q) as usize;
        let inline = inline..inline + std::mem::size_of_val(&q);
        let bank = q.bank_region_for_test().0 as usize;
        let shown = std::ptr::from_ref(&**q.shown) as usize;
        assert!(!inline.contains(&bank));
        assert!(!inline.contains(&shown));
        let moved = std::mem::take(&mut q);
        assert_eq!(moved.bank_region_for_test().0 as usize, bank);
        assert_eq!(std::ptr::from_ref(&**moved.shown) as usize, shown);
    }

    #[test]
    fn random_failure_does_not_leave_a_submittable_choice() {
        let mut q = BackupQuiz::default();
        let c = q.begin(&WORDS, draw).unwrap();
        assert!(matches!(
            q.choose(&WORDS, c.generation, correct(&c), || Err(
                VaultError::EntropyUnavailable
            )),
            Err(VaultError::EntropyUnavailable)
        ));
        assert!(!q.verified());
        assert!(q.shown.iter().all(|word| *word == 0));
        assert!(q.choose(&WORDS, c.generation, correct(&c), draw).is_err());
        assert!(q.return_to_words().is_err());
    }
}
