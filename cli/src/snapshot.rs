//! Import the rotating v2 checkpoints written by the original Nockville bootstrap.
//! The envelope and checksum match nockapp's JammedCheckpointV2. State exports
//! from newer bootstraps are already in the portable format accepted by --state-jam.
use std::{fs, io, path::Path};

fn invalid() -> io::Error {
    io::Error::new(
        io::ErrorKind::InvalidData,
        "invalid Nockchain v2 checkpoint",
    )
}

struct State {
    kernel: [u8; 32],
    event: u64,
    jam: Vec<u8>,
}

fn read_checkpoint(path: &Path) -> io::Result<State> {
    let data = fs::read(path)?;
    let config = bincode::config::standard();
    let ((magic, version, payload), used): ((u64, u32, &[u8]), _) =
        bincode::borrow_decode_from_slice(&data, config).map_err(|_| invalid())?;
    if magic != u64::from_le_bytes(*b"CHKJAM\0\0") || version != 2 || used != data.len() {
        return Err(invalid());
    }
    type Payload<'a> = ([u8; 32], [u8; 32], u64, &'a [u8], &'a [u8]);
    let ((kernel, checksum, event, cold, jam), used): (Payload<'_>, _) =
        bincode::borrow_decode_from_slice(payload, config).map_err(|_| invalid())?;
    let mut hash = blake3::Hasher::new();
    hash.update(&event.to_le_bytes());
    for bytes in [cold, jam] {
        hash.update(&(bytes.len() as u64).to_le_bytes());
        hash.update(bytes);
    }
    if used != payload.len() || hash.finalize().as_bytes() != &checksum {
        return Err(invalid());
    }
    Ok(State {
        kernel,
        event,
        jam: jam.to_vec(),
    })
}

/// Convert the newest valid slot, independent of checkout/copy timestamps.
pub fn export_legacy(dir: &Path, dest: &Path) -> io::Result<()> {
    let state = match (
        read_checkpoint(&dir.join("0.chkjam")),
        read_checkpoint(&dir.join("1.chkjam")),
    ) {
        (Ok(a), Ok(b)) if a.event > b.event => a,
        (_, Ok(b)) => b,
        (Ok(a), Err(_)) => a,
        (Err(a), Err(b)) => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                format!(
                    "no usable checkpoint in {} (slot 0: {a}, slot 1: {b})",
                    dir.display()
                ),
            ))
        }
    };
    let magic = u64::from_le_bytes(*b"EXPJAM\0\0");
    let bytes = bincode::encode_to_vec(
        (magic, 0u32, state.kernel, state.event, state.jam),
        bincode::config::standard(),
    )
    .map_err(io::Error::other)?;
    fs::write(dest, bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn checkpoint(event: u64, jam: &[u8]) -> Vec<u8> {
        let mut hash = blake3::Hasher::new();
        hash.update(&event.to_le_bytes());
        hash.update(&0u64.to_le_bytes()); // empty cold cache
        hash.update(&(jam.len() as u64).to_le_bytes());
        hash.update(jam);
        let payload = (
            [42u8; 32],
            *hash.finalize().as_bytes(),
            event,
            &[] as &[u8],
            jam,
        );
        let config = bincode::config::standard();
        let envelope = (
            u64::from_le_bytes(*b"CHKJAM\0\0"),
            2u32,
            bincode::encode_to_vec(payload, config).unwrap(),
        );
        bincode::encode_to_vec(envelope, config).unwrap()
    }

    #[test]
    fn exports_newest_valid_slot_and_recovers_from_corruption() {
        let dir = std::env::temp_dir().join(format!("nockville-slot-test-{}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        let dest = dir.join("state.jam");
        let slots = [
            ("0.chkjam", 301, b"new".as_slice()),
            ("1.chkjam", 300, b"old".as_slice()),
        ];
        for (slot, event, jam) in slots {
            fs::write(dir.join(slot), checkpoint(event, jam)).unwrap();
        }
        for (slot, expected, expected_jam) in slots {
            export_legacy(&dir, &dest).unwrap();
            let bytes = fs::read(&dest).unwrap();
            type Export<'a> = (u64, u32, [u8; 32], u64, &'a [u8]);
            let ((magic, version, kernel, event, jam), used): (Export<'_>, _) =
                bincode::borrow_decode_from_slice(&bytes, bincode::config::standard()).unwrap();
            assert_eq!((magic.to_le_bytes(), version), (*b"EXPJAM\0\0", 0));
            assert_eq!((kernel, event, jam), ([42; 32], expected, expected_jam));
            assert_eq!(used, bytes.len());
            let path = dir.join(slot);
            let mut corrupt = fs::read(&path).unwrap();
            *corrupt.last_mut().unwrap() ^= 1;
            fs::write(path, corrupt).unwrap();
        }
        assert!(export_legacy(&dir, &dest).is_err());
        fs::remove_dir_all(dir).unwrap();
    }
}
