//! 随机与权重算法。对应旧项目 WheelView 的旋转结果计算、随机数生成器。

use crate::error::CoreError;
use crate::models::WeightedOption;
use rand::rngs::StdRng;
use rand::{Rng, SeedableRng};
use serde::Serialize;

#[derive(Debug, Serialize, PartialEq)]
pub struct PickResult {
    /// 命中的下标；无可用选项时为 None
    pub index: Option<usize>,
    pub label: String,
    /// 该选项权重 / 总权重
    pub probability: f64,
}

/// 按权重抽取一个选项。seed 为 0 时使用系统熵。
pub fn weighted_pick(options: &[WeightedOption], seed: u64) -> Result<PickResult, CoreError> {
    let active: Vec<&WeightedOption> = options
        .iter()
        .filter(|o| o.weight > 0 && !o.label.trim().is_empty())
        .collect();

    if active.is_empty() {
        return Ok(PickResult { index: None, label: String::new(), probability: 0.0 });
    }

    let total: u64 = active.iter().map(|o| o.weight as u64).sum();
    let mut rng = if seed == 0 {
        StdRng::from_entropy()
    } else {
        StdRng::seed_from_u64(seed)
    };
    let mut ticket = rng.gen_range(0..total);

    for (idx, option) in options.iter().enumerate() {
        if option.weight == 0 || option.label.trim().is_empty() {
            continue;
        }
        if ticket < option.weight as u64 {
            return Ok(PickResult {
                index: Some(idx),
                label: option.label.clone(),
                probability: option.weight as f64 / total as f64,
            });
        }
        ticket -= option.weight as u64;
    }

    Err(CoreError::InvalidWeight("权重求和与抽样不一致".to_string()))
}

#[derive(Debug, Serialize, PartialEq)]
pub struct DiceResult {
    pub is_heads: bool,
}

/// 抛硬币。seed=0 使用系统熵。
pub fn flip_coin(seed: u64) -> bool {
    let mut rng = if seed == 0 {
        StdRng::from_entropy()
    } else {
        StdRng::seed_from_u64(seed)
    };
    rng.gen_bool(0.5)
}

/// 生成 [min, max] 闭区间内的 count 个随机整数。
pub fn random_ints(min: i64, max: i64, count: usize, seed: u64) -> Result<Vec<i64>, CoreError> {
    if max < min {
        return Err(CoreError::InvalidWeight("最大值不能小于最小值".to_string()));
    }
    if count > 10_000 {
        return Err(CoreError::InvalidWeight("单次最多生成 10000 个数字".to_string()));
    }
    let mut rng = if seed == 0 {
        StdRng::from_entropy()
    } else {
        StdRng::seed_from_u64(seed)
    };
    Ok((0..count).map(|_| rng.gen_range(min..=max)).collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn opts() -> Vec<WeightedOption> {
        vec![
            WeightedOption { label: "A".into(), weight: 1 },
            WeightedOption { label: "B".into(), weight: 9 },
        ]
    }

    #[test]
    fn zero_weight_is_skipped() {
        let r = weighted_pick(&opts(), 42).unwrap();
        assert!(r.index.is_some());
        assert!(r.probability > 0.0 && r.probability <= 1.0);
    }

    #[test]
    fn all_disabled_returns_none() {
        let r = weighted_pick(&[WeightedOption { label: "A".into(), weight: 0 }], 0).unwrap();
        assert_eq!(r.index, None);
    }

    #[test]
    fn same_seed_is_deterministic() {
        assert_eq!(weighted_pick(&opts(), 7).unwrap(), weighted_pick(&opts(), 7).unwrap());
    }

    #[test]
    fn random_ints_respects_range() {
        let v = random_ints(1, 6, 100, 3).unwrap();
        assert_eq!(v.len(), 100);
        assert!(v.iter().all(|n| (1..=6).contains(n)));
    }
}
