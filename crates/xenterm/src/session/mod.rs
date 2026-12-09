#[path = "impls/prompt_queue.rs"]
mod prompt_queue;
#[path = "protocol.rs"]
pub(crate) mod protocol;
#[path = "struct/prompts.rs"]
mod prompts;
#[path = "impls/session.rs"]
mod session;

// The connect-path context a second frontend builds for a session pump. The
// Flutter bridge currently drives its own pump in `crate::frontend`, so nothing
// outside this module names it yet; keep the export for the session layer's
// connect path rather than re-opening the pump API piecemeal.
#[allow(unused_imports)]
pub(crate) use prompts::ConnectCtx;
// The queueing policy over those types: which prompt is shown, which merges into
// one already on screen, and what an answer means. Shared by both frontends, because
// two answers to "has this host been confirmed" would be two security policies.
// `PromptOutcome` stays inside: callers ask it `should_show()` rather than matching,
// so the enum is an implementation detail of the answer.
#[allow(unused_imports)]
pub(crate) use prompt_queue::{
    abort_window, credential_prompt, enqueue_credential, enqueue_host_key, enqueue_mfa,
    forget_credentials, host_key_prompt, mfa_prompt, resolve_credential, resolve_host_key,
    resolve_mfa,
};
