use std::path::Path;

use super::RestConfig;

/// An explicit process-only switch; never persist a hosted key in device settings.
pub(crate) fn startup_config(device_root: &Path) -> Result<Option<RestConfig>, String> {
    match std::env::var("ALM_HOSTED_REST") {
        Err(std::env::VarError::NotPresent) => Ok(super::read(device_root)),
        Ok(value) if value == "1" => {
            let url = std::env::var("SUPABASE_URL").map_err(|_| "Invalid hosted configuration")?;
            let key = std::env::var("SUPABASE_PUBLISHABLE_KEY")
                .map_err(|_| "Invalid hosted configuration")?;
            let host = url
                .strip_prefix("https://")
                .unwrap_or("")
                .trim_end_matches('/');
            if host.is_empty()
                || !host
                    .bytes()
                    .all(|c| c.is_ascii_alphanumeric() || c == b'.' || c == b'-')
                || key.is_empty()
                || key.bytes().any(|c| c.is_ascii_whitespace())
            {
                return Err("Invalid hosted configuration".into());
            }
            Ok(Some(RestConfig {
                url: format!("https://{host}/rest/v1"),
                auth: format!("https://{host}/auth/v1"),
                apikey: key,
            }))
        }
        Ok(_) | Err(std::env::VarError::NotUnicode(_)) => {
            Err("Invalid hosted configuration".into())
        }
    }
}
