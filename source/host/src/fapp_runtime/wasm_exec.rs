//! Zero-unsafe, zero-JIT WebAssembly binary validator and deterministic fuel/memory-budgeted
//! portable logic sandbox (`WasmLogicRuntime`) for `.fapp` `logic/plugin.wasm` modules.
//!
//! Strictly compliant with App Store Guideline 3.3.2 (no W^X / JIT code generation).

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use thiserror::Error;

/// Default hard resource bounds for `.fapp` WASM modules.
pub const DEFAULT_WASM_MAX_MODULE_BYTES: usize = 16 * 1024 * 1024;
pub const DEFAULT_WASM_MAX_MEMORY_PAGES: u32 = 256; // 16 MiB linear memory
pub const DEFAULT_WASM_MAX_FUNCTIONS: usize = 16_384;
pub const DEFAULT_WASM_MAX_EXPORTS: usize = 4_096;
pub const DEFAULT_WASM_DEFAULT_FUEL: u64 = 100_000;
pub const DEFAULT_WASM_MAX_CALL_DEPTH: usize = 64;
pub const WASM_PAGE_BYTES: usize = 65_536;

/// Allowed WASM import module namespaces for portable `.fapp` logic plugins.
pub const ALLOWED_WASM_IMPORT_MODULES: &[&str] =
    &["fabushi_host", "env", "wbg", "__wbindgen_placeholder__"];

/// Errors raised during WASM validation or fuel/memory-budgeted execution.
#[derive(Debug, Error, PartialEq, Eq)]
pub enum WasmError {
    #[error("WASM module size {size} exceeds maximum allowed {max} bytes")]
    ModuleTooLarge { size: usize, max: usize },
    #[error("invalid WASM magic header or unsupported binary version")]
    InvalidMagicOrVersion,
    #[error("malformed WASM binary at byte offset {offset}: {reason}")]
    MalformedBinary { offset: usize, reason: String },
    #[error("out-of-order WASM section id {section_id}")]
    OutOfOrderSection { section_id: u8 },
    #[error("disallowed WASM import `{module}.{name}`")]
    DisallowedImport { module: String, name: String },
    #[error(
        "WASM linear memory limit exceeded: requested {requested_pages} pages (max {max_pages})"
    )]
    MemoryBudgetExceeded {
        requested_pages: u32,
        max_pages: u32,
    },
    #[error("WASM function count {count} exceeds maximum {max}")]
    TooManyFunctions { count: usize, max: usize },
    #[error("WASM export `{name}` not found")]
    ExportNotFound { name: String },
    #[error("WASM argument mismatch for `{name}`: expected {expected} args, got {got}")]
    ArgumentMismatch {
        name: String,
        expected: usize,
        got: usize,
    },
    #[error("WASM execution halted: fuel budget exhausted ({fuel_limit} steps)")]
    FuelExhausted { fuel_limit: u64 },
    #[error("WASM execution trapped: {reason}")]
    Trap { reason: String },
    #[error("WASM call stack depth exceeded limit ({max_depth})")]
    CallStackOverflow { max_depth: usize },
    #[error("unsupported WASM opcode `0x{opcode:02x}` in deterministic interpreter")]
    UnsupportedOpcode { opcode: u8 },
}

/// Resource and import sandbox limits enforced by [`WasmLogicRuntime`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmSandboxLimits {
    pub max_module_bytes: usize,
    pub max_memory_pages: u32,
    pub max_functions: usize,
    pub max_exports: usize,
    pub fuel_budget: u64,
    pub max_call_depth: usize,
    pub allowed_import_modules: BTreeSet<String>,
}

impl Default for WasmSandboxLimits {
    fn default() -> Self {
        Self {
            max_module_bytes: DEFAULT_WASM_MAX_MODULE_BYTES,
            max_memory_pages: DEFAULT_WASM_MAX_MEMORY_PAGES,
            max_functions: DEFAULT_WASM_MAX_FUNCTIONS,
            max_exports: DEFAULT_WASM_MAX_EXPORTS,
            fuel_budget: DEFAULT_WASM_DEFAULT_FUEL,
            max_call_depth: DEFAULT_WASM_MAX_CALL_DEPTH,
            allowed_import_modules: ALLOWED_WASM_IMPORT_MODULES
                .iter()
                .map(|s| (*s).to_string())
                .collect(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WasmValType {
    I32,
    I64,
    F32,
    F64,
    Other(u8),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WasmVal {
    I32(i32),
    I64(i64),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmFuncType {
    pub params: Vec<WasmValType>,
    pub results: Vec<WasmValType>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmImport {
    pub module: String,
    pub name: String,
    pub kind: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmExport {
    pub name: String,
    pub kind: u8,
    pub index: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ParsedCodeBody {
    local_count: usize,
    instructions: Vec<u8>,
}

/// Verified metadata and parsed bytecode summary for a `.fapp` WASM module.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ValidatedWasmModule {
    pub sha256: String,
    pub byte_len: usize,
    pub types: Vec<WasmFuncType>,
    pub imports: Vec<WasmImport>,
    pub imported_func_count: usize,
    pub defined_func_type_indices: Vec<u32>,
    pub exports: Vec<WasmExport>,
    pub initial_memory_pages: u32,
    pub max_memory_pages: Option<u32>,
    #[serde(skip)]
    code_bodies: Vec<ParsedCodeBody>,
}

impl ValidatedWasmModule {
    pub fn exported_function_names(&self) -> Vec<String> {
        self.exports
            .iter()
            .filter(|e| e.kind == 0)
            .map(|e| e.name.clone())
            .collect()
    }
}

/// Outcome of a single metered WASM export execution.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WasmExecutionResult {
    pub values: Vec<WasmVal>,
    pub fuel_consumed: u64,
    pub memory_bytes_allocated: usize,
}

/// Pluggable execution backend trait for portable WASM logic plugins.
pub trait WasmSandboxBackend: Send + Sync {
    fn execute_export(
        &self,
        module: &ValidatedWasmModule,
        export_name: &str,
        args: &[WasmVal],
        limits: &WasmSandboxLimits,
    ) -> Result<WasmExecutionResult, WasmError>;
}

/// Zero-unsafe, zero-JIT deterministic WebAssembly MVP interpreter with strict fuel
/// and call-depth metering.
#[derive(Debug, Default)]
pub struct DeterministicWasmInterpreter;

impl WasmSandboxBackend for DeterministicWasmInterpreter {
    fn execute_export(
        &self,
        module: &ValidatedWasmModule,
        export_name: &str,
        args: &[WasmVal],
        limits: &WasmSandboxLimits,
    ) -> Result<WasmExecutionResult, WasmError> {
        let export = module
            .exports
            .iter()
            .find(|e| e.kind == 0 && e.name == export_name)
            .ok_or_else(|| WasmError::ExportNotFound {
                name: export_name.to_string(),
            })?;

        let mem_pages = module.initial_memory_pages;
        if mem_pages > limits.max_memory_pages {
            return Err(WasmError::MemoryBudgetExceeded {
                requested_pages: mem_pages,
                max_pages: limits.max_memory_pages,
            });
        }
        let memory_bytes = (mem_pages as usize).saturating_mul(WASM_PAGE_BYTES);
        let mut fuel_left = limits.fuel_budget;
        let values = eval_function(
            module,
            export.index as usize,
            args,
            &mut fuel_left,
            limits.fuel_budget,
            0,
            limits.max_call_depth,
        )?;
        Ok(WasmExecutionResult {
            values,
            fuel_consumed: limits.fuel_budget.saturating_sub(fuel_left),
            memory_bytes_allocated: memory_bytes,
        })
    }
}

/// Portable, zero-JIT WASM logic validator and metered execution runtime.
#[derive(Clone)]
pub struct WasmLogicRuntime {
    limits: WasmSandboxLimits,
    backend: Arc<dyn WasmSandboxBackend>,
}

impl Default for WasmLogicRuntime {
    fn default() -> Self {
        Self::new(WasmSandboxLimits::default())
    }
}

impl WasmLogicRuntime {
    pub fn new(limits: WasmSandboxLimits) -> Self {
        Self {
            limits,
            backend: Arc::new(DeterministicWasmInterpreter),
        }
    }

    pub fn limits(&self) -> &WasmSandboxLimits {
        &self.limits
    }

    pub fn validate(&self, bytes: &[u8]) -> Result<ValidatedWasmModule, WasmError> {
        validate_wasm_module(bytes, &self.limits)
    }

    pub fn execute_export(
        &self,
        module: &ValidatedWasmModule,
        export_name: &str,
        args: &[WasmVal],
    ) -> Result<WasmExecutionResult, WasmError> {
        self.backend
            .execute_export(module, export_name, args, &self.limits)
    }
}

/// Validates a WebAssembly MVP/1.0 binary against structural, import, and memory limits.
pub fn validate_wasm_module(
    bytes: &[u8],
    limits: &WasmSandboxLimits,
) -> Result<ValidatedWasmModule, WasmError> {
    if bytes.len() > limits.max_module_bytes {
        return Err(WasmError::ModuleTooLarge {
            size: bytes.len(),
            max: limits.max_module_bytes,
        });
    }
    if bytes.len() < 8 || &bytes[0..4] != b"\0asm" || &bytes[4..8] != b"\x01\0\0\0" {
        return Err(WasmError::InvalidMagicOrVersion);
    }

    let mut pos = 8usize;
    let mut last_section_order = 0u8;
    let mut types = Vec::new();
    let mut imports = Vec::new();
    let mut imported_func_count = 0usize;
    let mut defined_func_type_indices = Vec::new();
    let mut exports = Vec::new();
    let mut initial_memory_pages = 0u32;
    let mut max_memory_pages = None;
    let mut code_bodies = Vec::new();

    while pos < bytes.len() {
        let sec_id = bytes[pos];
        pos += 1;
        let sec_len = read_leb_u32_slice(bytes, &mut pos)? as usize;
        let sec_end = pos
            .checked_add(sec_len)
            .filter(|&e| e <= bytes.len())
            .ok_or(WasmError::MalformedBinary {
                offset: pos,
                reason: "section extends past EOF".to_string(),
            })?;
        let sec = &bytes[pos..sec_end];
        pos = sec_end;

        if sec_id != 0 {
            let order_rank = if sec_id == 12 {
                10
            } else if sec_id >= 10 {
                sec_id + 1
            } else {
                sec_id
            };
            if order_rank <= last_section_order || sec_id > 12 {
                return Err(WasmError::OutOfOrderSection { section_id: sec_id });
            }
            last_section_order = order_rank;
        }

        let mut sp = 0usize;
        match sec_id {
            1 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                for _ in 0..count {
                    let form = read_byte(sec, &mut sp)?;
                    if form != 0x60 {
                        return Err(WasmError::MalformedBinary {
                            offset: sp,
                            reason: format!("expected functype 0x60, got 0x{form:02x}"),
                        });
                    }
                    let p_len = read_leb_u32_slice(sec, &mut sp)? as usize;
                    let mut params = Vec::with_capacity(p_len.min(64));
                    for _ in 0..p_len {
                        params.push(decode_valtype(read_byte(sec, &mut sp)?));
                    }
                    let r_len = read_leb_u32_slice(sec, &mut sp)? as usize;
                    let mut results = Vec::with_capacity(r_len.min(16));
                    for _ in 0..r_len {
                        results.push(decode_valtype(read_byte(sec, &mut sp)?));
                    }
                    types.push(WasmFuncType { params, results });
                }
            }
            2 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                for _ in 0..count {
                    let module_name = read_wasm_name(sec, &mut sp)?;
                    let field_name = read_wasm_name(sec, &mut sp)?;
                    if !limits.allowed_import_modules.contains(&module_name) {
                        return Err(WasmError::DisallowedImport {
                            module: module_name,
                            name: field_name,
                        });
                    }
                    let kind = read_byte(sec, &mut sp)?;
                    match kind {
                        0x00 => {
                            let _ty_idx = read_leb_u32_slice(sec, &mut sp)?;
                            imported_func_count += 1;
                        }
                        0x01 => {
                            let _elem_ty = read_byte(sec, &mut sp)?;
                            let _ = read_limits(sec, &mut sp)?;
                        }
                        0x02 => {
                            let (init, max) = read_limits(sec, &mut sp)?;
                            check_memory_limits(init, max, limits.max_memory_pages)?;
                            initial_memory_pages = initial_memory_pages.max(init);
                            max_memory_pages = max;
                        }
                        0x03 => {
                            let _val_ty = read_byte(sec, &mut sp)?;
                            let _mutability = read_byte(sec, &mut sp)?;
                        }
                        _ => {
                            return Err(WasmError::MalformedBinary {
                                offset: sp,
                                reason: format!("invalid import kind 0x{kind:02x}"),
                            });
                        }
                    }
                    imports.push(WasmImport {
                        module: module_name,
                        name: field_name,
                        kind,
                    });
                }
            }
            3 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                if imported_func_count + count > limits.max_functions {
                    return Err(WasmError::TooManyFunctions {
                        count: imported_func_count + count,
                        max: limits.max_functions,
                    });
                }
                for _ in 0..count {
                    defined_func_type_indices.push(read_leb_u32_slice(sec, &mut sp)?);
                }
            }
            5 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                for _ in 0..count {
                    let (init, max) = read_limits(sec, &mut sp)?;
                    check_memory_limits(init, max, limits.max_memory_pages)?;
                    initial_memory_pages = initial_memory_pages.max(init);
                    max_memory_pages = max;
                }
            }
            7 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                if count > limits.max_exports {
                    return Err(WasmError::MalformedBinary {
                        offset: sp,
                        reason: format!("export count {count} exceeds max {}", limits.max_exports),
                    });
                }
                let mut seen = BTreeMap::new();
                for _ in 0..count {
                    let name = read_wasm_name(sec, &mut sp)?;
                    let kind = read_byte(sec, &mut sp)?;
                    let index = read_leb_u32_slice(sec, &mut sp)?;
                    if seen.insert(name.clone(), ()).is_some() {
                        return Err(WasmError::MalformedBinary {
                            offset: sp,
                            reason: format!("duplicate export `{name}`"),
                        });
                    }
                    exports.push(WasmExport { name, kind, index });
                }
            }
            10 => {
                let count = read_leb_u32_slice(sec, &mut sp)? as usize;
                if count != defined_func_type_indices.len() {
                    return Err(WasmError::MalformedBinary {
                        offset: sp,
                        reason: format!(
                            "code body count {count} does not match function count {}",
                            defined_func_type_indices.len()
                        ),
                    });
                }
                for _ in 0..count {
                    let body_len = read_leb_u32_slice(sec, &mut sp)? as usize;
                    let body_end = sp.checked_add(body_len).filter(|&e| e <= sec.len()).ok_or(
                        WasmError::MalformedBinary {
                            offset: sp,
                            reason: "code body extends past section".to_string(),
                        },
                    )?;
                    let body_slice = &sec[sp..body_end];
                    sp = body_end;
                    let mut bp = 0usize;
                    let local_groups = read_leb_u32_slice(body_slice, &mut bp)? as usize;
                    let mut local_count = 0usize;
                    for _ in 0..local_groups {
                        let n = read_leb_u32_slice(body_slice, &mut bp)? as usize;
                        let _ty = read_byte(body_slice, &mut bp)?;
                        local_count = local_count.saturating_add(n);
                    }
                    code_bodies.push(ParsedCodeBody {
                        local_count,
                        instructions: body_slice[bp..].to_vec(),
                    });
                }
            }
            _ => {}
        }
    }

    let mut hasher = Sha256::new();
    hasher.update(bytes);
    Ok(ValidatedWasmModule {
        sha256: hex::encode(hasher.finalize()),
        byte_len: bytes.len(),
        types,
        imports,
        imported_func_count,
        defined_func_type_indices,
        exports,
        initial_memory_pages,
        max_memory_pages,
        code_bodies,
    })
}

fn eval_function(
    module: &ValidatedWasmModule,
    func_index: usize,
    args: &[WasmVal],
    fuel_left: &mut u64,
    fuel_limit: u64,
    depth: usize,
    max_depth: usize,
) -> Result<Vec<WasmVal>, WasmError> {
    if depth >= max_depth {
        return Err(WasmError::CallStackOverflow { max_depth });
    }
    if func_index < module.imported_func_count {
        return Err(WasmError::Trap {
            reason: "imported host function cannot be invoked in pure offline mode".to_string(),
        });
    }
    let defined_idx = func_index - module.imported_func_count;
    let type_idx = *module
        .defined_func_type_indices
        .get(defined_idx)
        .ok_or_else(|| WasmError::Trap {
            reason: format!("function index {func_index} out of bounds"),
        })? as usize;
    let sig = module
        .types
        .get(type_idx)
        .ok_or_else(|| WasmError::Trap {
            reason: format!("type index {type_idx} out of bounds"),
        })?;
    if args.len() != sig.params.len() {
        return Err(WasmError::ArgumentMismatch {
            name: format!("func#{func_index}"),
            expected: sig.params.len(),
            got: args.len(),
        });
    }
    let body = module
        .code_bodies
        .get(defined_idx)
        .ok_or_else(|| WasmError::Trap {
            reason: format!("missing code body for function {func_index}"),
        })?;

    let mut locals = Vec::with_capacity(args.len() + body.local_count);
    locals.extend_from_slice(args);
    locals.resize(args.len() + body.local_count, WasmVal::I32(0));

    let mut stack: Vec<WasmVal> = Vec::new();
    let code = &body.instructions;
    let mut pc = 0usize;
    let mut control_stack: Vec<(u8, usize)> = Vec::new();

    while pc < code.len() {
        if *fuel_left == 0 {
            return Err(WasmError::FuelExhausted { fuel_limit });
        }
        *fuel_left -= 1;

        let op = code[pc];
        pc += 1;
        match op {
            0x00 => {
                return Err(WasmError::Trap {
                    reason: "unreachable instruction executed".to_string(),
                });
            }
            0x01 => {}
            0x02 | 0x03 => {
                if pc >= code.len() {
                    return Err(WasmError::Trap {
                        reason: "truncated blocktype".to_string(),
                    });
                }
                pc += 1;
                control_stack.push((op, pc));
            }
            0x0B => {
                if control_stack.pop().is_none() {
                    break;
                }
            }
            0x0C => {
                let depth_u = read_leb_u32_slice(code, &mut pc)?;
                branch_to(&mut control_stack, depth_u as usize, code, &mut pc)?;
            }
            0x0D => {
                let depth_u = read_leb_u32_slice(code, &mut pc)?;
                let cond = pop_i32(&mut stack)?;
                if cond != 0 {
                    branch_to(&mut control_stack, depth_u as usize, code, &mut pc)?;
                }
            }
            0x0F => break,
            0x10 => {
                let callee = read_leb_u32_slice(code, &mut pc)? as usize;
                let callee_def = callee
                    .checked_sub(module.imported_func_count)
                    .ok_or_else(|| WasmError::Trap {
                        reason: "calling imported function unsupported in pure mode".to_string(),
                    })?;
                let callee_ty_idx = *module
                    .defined_func_type_indices
                    .get(callee_def)
                    .ok_or_else(|| WasmError::Trap {
                        reason: "callee index out of bounds".to_string(),
                    })? as usize;
                let callee_sig = &module.types[callee_ty_idx];
                if stack.len() < callee_sig.params.len() {
                    return Err(WasmError::Trap {
                        reason: "stack underflow on call".to_string(),
                    });
                }
                let start = stack.len() - callee_sig.params.len();
                let call_args = stack.split_off(start);
                let ret = eval_function(
                    module,
                    callee,
                    &call_args,
                    fuel_left,
                    fuel_limit,
                    depth + 1,
                    max_depth,
                )?;
                stack.extend(ret);
            }
            0x1A => {
                stack.pop().ok_or_else(|| WasmError::Trap {
                    reason: "stack underflow on drop".to_string(),
                })?;
            }
            0x1B => {
                let cond = pop_i32(&mut stack)?;
                let v2 = stack.pop().ok_or_else(|| WasmError::Trap {
                    reason: "stack underflow on select".to_string(),
                })?;
                let v1 = stack.pop().ok_or_else(|| WasmError::Trap {
                    reason: "stack underflow on select".to_string(),
                })?;
                stack.push(if cond != 0 { v1 } else { v2 });
            }
            0x20 => {
                let idx = read_leb_u32_slice(code, &mut pc)? as usize;
                let v = *locals.get(idx).ok_or_else(|| WasmError::Trap {
                    reason: "local.get out of bounds".to_string(),
                })?;
                stack.push(v);
            }
            0x21 => {
                let idx = read_leb_u32_slice(code, &mut pc)? as usize;
                let v = stack.pop().ok_or_else(|| WasmError::Trap {
                    reason: "stack underflow on local.set".to_string(),
                })?;
                let slot = locals.get_mut(idx).ok_or_else(|| WasmError::Trap {
                    reason: "local.set out of bounds".to_string(),
                })?;
                *slot = v;
            }
            0x22 => {
                let idx = read_leb_u32_slice(code, &mut pc)? as usize;
                let v = *stack.last().ok_or_else(|| WasmError::Trap {
                    reason: "stack underflow on local.tee".to_string(),
                })?;
                let slot = locals.get_mut(idx).ok_or_else(|| WasmError::Trap {
                    reason: "local.tee out of bounds".to_string(),
                })?;
                *slot = v;
            }
            0x41 => {
                let v = read_leb_i32_slice(code, &mut pc)?;
                stack.push(WasmVal::I32(v));
            }
            0x42 => {
                let v = read_leb_i64_slice(code, &mut pc)?;
                stack.push(WasmVal::I64(v));
            }
            0x45 => {
                let a = pop_i32(&mut stack)?;
                stack.push(WasmVal::I32(i32::from(a == 0)));
            }
            0x46..=0x4F => {
                let b = pop_i32(&mut stack)?;
                let a = pop_i32(&mut stack)?;
                let res = match op {
                    0x46 => a == b,
                    0x47 => a != b,
                    0x48 => a < b,
                    0x49 => (a as u32) < (b as u32),
                    0x4A => a > b,
                    0x4B => (a as u32) > (b as u32),
                    0x4C => a <= b,
                    0x4D => (a as u32) <= (b as u32),
                    0x4E => a >= b,
                    _ => (a as u32) >= (b as u32),
                };
                stack.push(WasmVal::I32(i32::from(res)));
            }
            0x6A..=0x78 => {
                let b = pop_i32(&mut stack)?;
                let a = pop_i32(&mut stack)?;
                let val = match op {
                    0x6A => a.wrapping_add(b),
                    0x6B => a.wrapping_sub(b),
                    0x6C => a.wrapping_mul(b),
                    0x6D => {
                        if b == 0 || (a == i32::MIN && b == -1) {
                            return Err(WasmError::Trap {
                                reason: "i32.div_s divide by zero or overflow".to_string(),
                            });
                        }
                        a.wrapping_div(b)
                    }
                    0x6E => {
                        if b == 0 {
                            return Err(WasmError::Trap {
                                reason: "i32.div_u divide by zero".to_string(),
                            });
                        }
                        ((a as u32) / (b as u32)) as i32
                    }
                    0x6F => {
                        if b == 0 {
                            return Err(WasmError::Trap {
                                reason: "i32.rem_s divide by zero".to_string(),
                            });
                        }
                        a.wrapping_rem(b)
                    }
                    0x71 => a & b,
                    0x72 => a | b,
                    0x73 => a ^ b,
                    0x74 => a.wrapping_shl(b as u32),
                    0x75 => a.wrapping_shr(b as u32),
                    0x76 => ((a as u32).wrapping_shr(b as u32)) as i32,
                    _ => return Err(WasmError::UnsupportedOpcode { opcode: op }),
                };
                stack.push(WasmVal::I32(val));
            }
            0x7C..=0x7E => {
                let b = pop_i64(&mut stack)?;
                let a = pop_i64(&mut stack)?;
                let val = match op {
                    0x7C => a.wrapping_add(b),
                    0x7D => a.wrapping_sub(b),
                    _ => a.wrapping_mul(b),
                };
                stack.push(WasmVal::I64(val));
            }
            other => return Err(WasmError::UnsupportedOpcode { opcode: other }),
        }
    }

    let wanted = sig.results.len();
    if stack.len() < wanted {
        return Err(WasmError::Trap {
            reason: format!("function returned fewer values than declared ({wanted})"),
        });
    }
    Ok(stack.split_off(stack.len() - wanted))
}

fn branch_to(
    control_stack: &mut Vec<(u8, usize)>,
    depth: usize,
    code: &[u8],
    pc: &mut usize,
) -> Result<(), WasmError> {
    if depth >= control_stack.len() {
        *pc = code.len();
        control_stack.clear();
        return Ok(());
    }
    let target_idx = control_stack.len() - 1 - depth;
    let (kind, start_pc) = control_stack[target_idx];
    if kind == 0x03 {
        control_stack.truncate(target_idx + 1);
        *pc = start_pc;
        Ok(())
    } else {
        control_stack.truncate(target_idx);
        let mut nesting = depth + 1;
        while *pc < code.len() && nesting > 0 {
            let b = code[*pc];
            *pc += 1;
            match b {
                0x02 | 0x03 | 0x04 => {
                    if *pc < code.len() {
                        *pc += 1;
                    }
                    nesting += 1;
                }
                0x0B => nesting -= 1,
                0x0C | 0x0D | 0x10 | 0x20..=0x24 => {
                    let _ = read_leb_u32_slice(code, pc)?;
                }
                0x41 => {
                    let _ = read_leb_i32_slice(code, pc)?;
                }
                0x42 => {
                    let _ = read_leb_i64_slice(code, pc)?;
                }
                _ => {}
            }
        }
        Ok(())
    }
}

fn pop_i32(stack: &mut Vec<WasmVal>) -> Result<i32, WasmError> {
    match stack.pop() {
        Some(WasmVal::I32(v)) => Ok(v),
        _ => Err(WasmError::Trap {
            reason: "expected i32 on operand stack".to_string(),
        }),
    }
}

fn pop_i64(stack: &mut Vec<WasmVal>) -> Result<i64, WasmError> {
    match stack.pop() {
        Some(WasmVal::I64(v)) => Ok(v),
        _ => Err(WasmError::Trap {
            reason: "expected i64 on operand stack".to_string(),
        }),
    }
}

fn check_memory_limits(init: u32, max: Option<u32>, cap: u32) -> Result<(), WasmError> {
    if init > cap {
        return Err(WasmError::MemoryBudgetExceeded {
            requested_pages: init,
            max_pages: cap,
        });
    }
    if let Some(m) = max {
        if m < init {
            return Err(WasmError::MalformedBinary {
                offset: 0,
                reason: "memory max < initial".to_string(),
            });
        }
        if m > cap {
            return Err(WasmError::MemoryBudgetExceeded {
                requested_pages: m,
                max_pages: cap,
            });
        }
    }
    Ok(())
}

fn decode_valtype(b: u8) -> WasmValType {
    match b {
        0x7F => WasmValType::I32,
        0x7E => WasmValType::I64,
        0x7D => WasmValType::F32,
        0x7C => WasmValType::F64,
        other => WasmValType::Other(other),
    }
}

fn read_byte(buf: &[u8], pos: &mut usize) -> Result<u8, WasmError> {
    let b = *buf.get(*pos).ok_or(WasmError::MalformedBinary {
        offset: *pos,
        reason: "unexpected EOF".to_string(),
    })?;
    *pos += 1;
    Ok(b)
}

fn read_limits(buf: &[u8], pos: &mut usize) -> Result<(u32, Option<u32>), WasmError> {
    let flags = read_byte(buf, pos)?;
    let init = read_leb_u32_slice(buf, pos)?;
    let max = match flags {
        0x00 => None,
        0x01 | 0x03 => Some(read_leb_u32_slice(buf, pos)?),
        _ => {
            return Err(WasmError::MalformedBinary {
                offset: *pos,
                reason: format!("invalid limits flag 0x{flags:02x}"),
            });
        }
    };
    Ok((init, max))
}

fn read_wasm_name(buf: &[u8], pos: &mut usize) -> Result<String, WasmError> {
    let len = read_leb_u32_slice(buf, pos)? as usize;
    let end = pos
        .checked_add(len)
        .filter(|&e| e <= buf.len())
        .ok_or(WasmError::MalformedBinary {
            offset: *pos,
            reason: "name extends past EOF".to_string(),
        })?;
    let s = std::str::from_utf8(&buf[*pos..end]).map_err(|_| WasmError::MalformedBinary {
        offset: *pos,
        reason: "invalid UTF-8 in WASM name".to_string(),
    })?;
    *pos = end;
    Ok(s.to_string())
}

fn read_leb_u32_slice(buf: &[u8], pos: &mut usize) -> Result<u32, WasmError> {
    let mut result = 0u32;
    let mut shift = 0u32;
    for _ in 0..5 {
        let byte = read_byte(buf, pos)?;
        result |= u32::from(byte & 0x7F) << shift;
        if (byte & 0x80) == 0 {
            return Ok(result);
        }
        shift += 7;
    }
    Err(WasmError::MalformedBinary {
        offset: *pos,
        reason: "u32 LEB128 overflow".to_string(),
    })
}

fn read_leb_i32_slice(buf: &[u8], pos: &mut usize) -> Result<i32, WasmError> {
    let mut result = 0i32;
    let mut shift = 0u32;
    for _ in 0..5 {
        let byte = read_byte(buf, pos)?;
        result |= i32::from(byte & 0x7F) << shift;
        shift += 7;
        if (byte & 0x80) == 0 {
            if shift < 32 && (byte & 0x40) != 0 {
                result |= !0i32 << shift;
            }
            return Ok(result);
        }
    }
    Err(WasmError::MalformedBinary {
        offset: *pos,
        reason: "i32 LEB128 overflow".to_string(),
    })
}

fn read_leb_i64_slice(buf: &[u8], pos: &mut usize) -> Result<i64, WasmError> {
    let mut result = 0i64;
    let mut shift = 0u32;
    for _ in 0..10 {
        let byte = read_byte(buf, pos)?;
        result |= i64::from(byte & 0x7F) << shift;
        shift += 7;
        if (byte & 0x80) == 0 {
            if shift < 64 && (byte & 0x40) != 0 {
                result |= !0i64 << shift;
            }
            return Ok(result);
        }
    }
    Err(WasmError::MalformedBinary {
        offset: *pos,
        reason: "i64 LEB128 overflow".to_string(),
    })
}
