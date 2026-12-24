use ephyra::{Config, check, gens};
use std::process::Command;

fn main() {
    // Shrinking the prefix changes the next signal event number. Resolve the
    // update ID from each real history, never from a previous trial.
    let cases = (
        gens::int(0u8..=3),
        gens::int(0u8..=5),
        gens::int(0u8..=3),
        gens::bool(),
    );
    let report = check(
        &Config::default()
            .name("signal_update_ids")
            .tests(8)
            .regressions_dir("bin/ephyra/regressions"),
        cases,
        |(prefix, skip, pattern, retry)| {
            let status = Command::new("python3")
                .arg("pkg/sdk-core/tests/generated_parity.py")
                .args([
                    prefix.to_string(),
                    skip.to_string(),
                    pattern.to_string(),
                    retry.to_string(),
                ])
                .status()
                .expect("launch generated Temporal case");
            status.success()
        },
    );
    report.assert_passed();
}
