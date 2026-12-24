use std::{env, fs};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let args = env::args_os().collect::<Vec<_>>();
    let component = wit_component::ComponentEncoder::default()
        .module(&fs::read(&args[1])?)?
        .validate(true)
        .encode()?;
    fs::write(&args[2], component)?;
    Ok(())
}
