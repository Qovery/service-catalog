//! StackBlueprint checks: the stack's own spec, the member tags its stages pin, and every wire
//! between them, read against each member's manifest at its tag. q-core runs the same checks again
//! when it creates a stack, so a rule changed here changes there too.

use super::{
    run_git_or_empty, validate_blueprint_tag, validate_sensitive_naming, validate_var_constraints,
    ValidateEngine, ValidateSpec, VarDecl,
};
use regex::Regex;
use serde::Deserialize;
use std::collections::{BTreeMap, BTreeSet, HashSet};
use std::path::Path;

const STAGE_NAME_PATTERN: &str = r"^[a-z][a-z0-9-]{0,29}$";
const MAX_STAGES: usize = 10;
const RELEASE_VERSION_PATTERN: &str = r"^\d+\.\d+\.\d+$";
const STACK_CREDENTIALS: &str = "cluster";
/// Where a Build stage publishes in the bucket: relative, no leading or trailing `/`.
const PREFIX_PATTERN: &str = r"^[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$";
/// The folder a Build stage reads in its image: absolute, never `/`, no `.` or `..` segment.
const FOLDER_PATTERN: &str = r"^(/\.?[A-Za-z0-9_-][A-Za-z0-9._-]*)+$";

/// A stage as written, its wires still raw: each is parsed alone so its errors name its key.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct RawStage {
    name: String,
    source: StageSource,
    tag: Option<String>,
    inputs: Option<BTreeMap<String, serde_yaml::Value>>,
    publish: Option<BTreeMap<String, serde_yaml::Value>>,
}

impl RawStage {
    /// The stage with its wires parsed, or one `<key>: <why>` line per wire that doesn't parse.
    fn into_stage(self) -> Result<StackStage, Vec<String>> {
        let mut problems = Vec::new();
        let mut parse = |key: String, raw: serde_yaml::Value| {
            serde_yaml::from_value::<Wire>(raw)
                .map_err(|e| problems.push(format!("{key}: {e}")))
                .ok()
        };
        let inputs = self.inputs.map(|inputs| {
            inputs
                .into_iter()
                .filter_map(|(name, raw)| {
                    Some((name.clone(), parse(format!("inputs.{name}"), raw)?))
                })
                .collect()
        });
        let mut unknown_keys = Vec::new();
        let publish = self.publish.map(|raw| {
            let mut publish = Publish::default();
            for (key, raw) in raw {
                let slot = match key.as_str() {
                    "folder" => &mut publish.folder,
                    "bucket" => &mut publish.bucket,
                    "region" => &mut publish.region,
                    "prefix" => &mut publish.prefix,
                    _ => {
                        unknown_keys.push(format!(
                            "publish.{key}: publish takes folder, bucket, region and prefix only; nothing is wired into the Build"
                        ));
                        continue;
                    }
                };
                *slot = parse(format!("publish.{key}"), raw);
            }
            publish
        });
        problems.extend(unknown_keys);
        if !problems.is_empty() {
            return Err(problems);
        }
        Ok(StackStage {
            name: self.name,
            source: self.source,
            tag: self.tag,
            inputs,
            publish,
        })
    }
}

struct StackStage {
    name: String,
    source: StageSource,
    tag: Option<String>,
    inputs: Option<BTreeMap<String, Wire>>,
    publish: Option<Publish>,
}

#[derive(Deserialize, Clone, Copy, PartialEq, Eq)]
enum StageSource {
    Blueprint,
    Build,
}

/// `{input: <stack variable>}`, `{output: <stage>.<output>}` or `{value: "<string>"}`.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Wire {
    input: Option<String>,
    output: Option<String>,
    value: Option<String>,
}

enum WireRef<'a> {
    Input(&'a str),
    Output { stage: &'a str, output: &'a str },
    Value(&'a str),
}

impl Wire {
    fn get(&self) -> Result<WireRef<'_>, String> {
        match (&self.input, &self.output, &self.value) {
            (Some(input), None, None) => Ok(WireRef::Input(input)),
            (None, Some(output), None) => match output.split_once('.') {
                Some((stage, name)) if !stage.is_empty() && !name.is_empty() => {
                    Ok(WireRef::Output {
                        stage,
                        output: name,
                    })
                }
                _ => Err(format!("output `{output}` must be `<stage>.<output>`")),
            },
            (None, None, Some(value)) => Ok(WireRef::Value(value)),
            _ => Err("set exactly one of input, output or value".to_string()),
        }
    }
}

#[derive(Default)]
struct Publish {
    folder: Option<Wire>,
    bucket: Option<Wire>,
    region: Option<Wire>,
    prefix: Option<Wire>,
}

impl Publish {
    fn wires(&self) -> [(&'static str, &Option<Wire>); 4] {
        [
            ("folder", &self.folder),
            ("bucket", &self.bucket),
            ("region", &self.region),
            ("prefix", &self.prefix),
        ]
    }
}

#[derive(Deserialize)]
struct MemberQbm {
    kind: Option<String>,
    #[serde(default)]
    spec: MemberSpec,
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct MemberSpec {
    engine: Option<ValidateEngine>,
    variables: Vec<VarDecl>,
    #[serde(rename = "contextVariables")]
    context_variables: Vec<VarDecl>,
    outputs: Vec<MemberOutput>,
}

#[derive(Deserialize)]
struct MemberOutput {
    name: String,
    #[serde(default)]
    sensitive: bool,
}

struct Member {
    tag: String,
    spec: MemberSpec,
}

/// Refuses any YAML anchor or alias in a stack's qbm.yml, returning false when it found one:
/// serde_yaml resolves aliases while q-core doesn't, so the two would read different stacks.
pub fn refuse_anchors_and_aliases(dir: &str, content: &str, errors: &mut Vec<String>) -> bool {
    let lines = anchor_and_alias_lines(content);
    if lines.is_empty() {
        return true;
    }
    let lines: Vec<String> = lines.iter().map(usize::to_string).collect();
    errors.push(format!(
        "{dir}: qbm.yml line {}: anchors (&name) and aliases (*name) aren't allowed in a StackBlueprint; write each value out",
        lines.join(", ")
    ));
    false
}

/// serde_yaml leaves no trace of an alias it resolved, so each `&x` or `*x` is probed instead: with
/// a space after the `&` or `*`, a real anchor or alias no longer parses (libyaml wants its name
/// right there), while the same text inside a scalar or a comment still does.
fn anchor_and_alias_lines(content: &str) -> BTreeSet<usize> {
    let bytes = content.as_bytes();
    let is_name_start = |b: u8| b.is_ascii_alphanumeric() || b == b'_' || b == b'-';
    (1..bytes.len())
        .filter(|&i| matches!(bytes[i - 1], b'&' | b'*') && is_name_start(bytes[i]))
        .filter(|&i| {
            let probe = format!("{} {}", &content[..i], &content[i..]);
            serde_yaml::from_str::<serde_yaml::Value>(&probe).is_err()
        })
        .map(|i| content[..i].matches('\n').count() + 1)
        .collect()
}

/// Reads `<dir>/qbm.yml` at a member's release tag. `Ok(None)` when this repo has no such tag.
pub fn member_qbm_at_tag(root: &Path, tag: &str) -> Result<Option<String>, String> {
    let commit = run_git_or_empty(
        root,
        &[
            "rev-parse",
            "-q",
            "--verify",
            &format!("refs/tags/{tag}^{{commit}}"),
        ],
    );
    let commit = commit.trim();
    if commit.is_empty() {
        return Ok(None);
    }
    let dir = tag.rsplit_once('/').map_or(tag, |(dir, _)| dir);
    let content = run_git_or_empty(root, &["show", &format!("{commit}:{dir}/qbm.yml")]);
    if content.trim().is_empty() {
        return Err(format!("tag `{tag}` holds no {dir}/qbm.yml"));
    }
    Ok(Some(content))
}

/// Checks a StackBlueprint. `load_member` returns a member's qbm.yml at a tag, `Ok(None)` when the
/// tag does not exist.
pub fn validate_stack(
    dir: &str,
    provider: &str,
    spec: &ValidateSpec,
    load_member: &dyn Fn(&str) -> Result<Option<String>, String>,
    errors: &mut Vec<String>,
) {
    if spec.engine.is_some() {
        errors.push(format!(
            "{dir}: spec.engine: a StackBlueprint has no engine; each stage pins a member that has one"
        ));
    }
    if !spec.context_variables.is_empty() {
        errors.push(format!(
            "{dir}: spec.contextVariables: a StackBlueprint declares none; q-core fills each member's own"
        ));
    }
    match spec.credentials.as_ref() {
        None => errors.push(format!(
            "{dir}: spec.credentials is required: set it to `{STACK_CREDENTIALS}`, the only mode a stack supports"
        )),
        Some(c) if c.as_str() == Some(STACK_CREDENTIALS) => {}
        Some(c) => errors.push(format!(
            "{dir}: spec.credentials is {}: set it to `{STACK_CREDENTIALS}`, the only mode a stack supports",
            serde_yaml::to_string(c).unwrap_or_default().trim()
        )),
    }
    for var in &spec.variables {
        validate_var_constraints(dir, var, errors);
        validate_sensitive_naming(dir, var, errors);
        if is_sensitive(var) && var.default.is_some() {
            errors.push(format!(
                "{dir}: spec.variables `{}`: a sensitive variable has no default; the person who creates the stack sets it",
                var.name
            ));
        }
    }

    let Some(stages) = parse_stages(dir, spec.stages.as_ref(), errors) else {
        return;
    };
    check_stage_names(dir, &stages, errors);

    let members = stages
        .iter()
        .map(|stage| match stage.source {
            StageSource::Blueprint => {
                load_checked_member(dir, provider, stage, load_member, errors)
            }
            StageSource::Build => None,
        })
        .collect();
    let stack = Stack {
        dir,
        variables: &spec.variables,
        stages: &stages,
        members,
    };

    let mut build_stage: Option<usize> = None;
    for (i, stage) in stages.iter().enumerate() {
        match stage.source {
            StageSource::Blueprint => stack.check_blueprint_stage(i, errors),
            StageSource::Build => {
                if let Some(first) = build_stage {
                    errors.push(stack.stage_error(
                        i,
                        "source",
                        &format!(
                            "a stack has at most one Build stage, and `{}` is one",
                            stages[first].name
                        ),
                    ));
                } else {
                    build_stage = Some(i);
                }
                stack.check_build_stage(i, errors);
            }
        }
    }

    let wired = wired_stack_variables(&stages);
    for var in &spec.variables {
        if !wired.contains(var.name.as_str()) {
            errors.push(format!(
                "{dir}: spec.variables `{}`: no stage uses it; wire it with {{input: {}}} or remove it",
                var.name, var.name
            ));
        }
    }
}

fn parse_stages(
    dir: &str,
    raw: Option<&serde_yaml::Value>,
    errors: &mut Vec<String>,
) -> Option<Vec<StackStage>> {
    let Some(raw) = raw else {
        errors.push(format!("{dir}: spec.stages required for StackBlueprint"));
        return None;
    };
    let Some(seq) = raw.as_sequence() else {
        errors.push(format!("{dir}: spec.stages must be a list of stages"));
        return None;
    };
    if seq.is_empty() || seq.len() > MAX_STAGES {
        errors.push(format!(
            "{dir}: spec.stages has {} stages; a stack has 1 to {MAX_STAGES}",
            seq.len()
        ));
    }
    let mut stages = Vec::with_capacity(seq.len());
    let mut all_parsed = true;
    for (i, raw_stage) in seq.iter().enumerate() {
        let label = raw_stage
            .get("name")
            .and_then(serde_yaml::Value::as_str)
            .map_or_else(
                || format!("spec.stages[{i}]"),
                |name: &str| format!("stage `{name}`"),
            );
        let problems = match serde_yaml::from_value::<RawStage>(raw_stage.clone()) {
            Err(e) => vec![e.to_string()],
            Ok(raw) => match raw.into_stage() {
                Ok(stage) => {
                    stages.push(stage);
                    continue;
                }
                Err(problems) => problems,
            },
        };
        errors.extend(problems.iter().map(|p| format!("{dir}: {label}: {p}")));
        all_parsed = false;
    }
    // Wires point at stages by name and position, so they mean nothing with a stage missing.
    all_parsed.then_some(stages)
}

fn check_stage_names(dir: &str, stages: &[StackStage], errors: &mut Vec<String>) {
    let name_re = Regex::new(STAGE_NAME_PATTERN).unwrap();
    let mut seen = HashSet::new();
    for stage in stages {
        if !name_re.is_match(&stage.name) {
            errors.push(format!(
                "{dir}: stage `{}`: name: must match {STAGE_NAME_PATTERN}",
                stage.name
            ));
        }
        if !seen.insert(stage.name.as_str()) {
            errors.push(format!(
                "{dir}: stage `{}`: name: another stage has it; stage names are unique",
                stage.name
            ));
        }
    }
}

fn load_checked_member(
    dir: &str,
    provider: &str,
    stage: &StackStage,
    load_member: &dyn Fn(&str) -> Result<Option<String>, String>,
    errors: &mut Vec<String>,
) -> Option<Member> {
    let mut fail = |message: String| {
        errors.push(format!("{dir}: stage `{}`: tag: {message}", stage.name));
        None
    };
    let Some(tag) = stage.tag.as_deref() else {
        return fail("a Blueprint stage pins its member's release tag, such as `<PROVIDER>/<service>/<major>/<X.Y.Z>`".to_string());
    };
    if let Err(e) = validate_blueprint_tag(tag) {
        return fail(e.to_string());
    }
    let (member_dir, version) = tag.rsplit_once('/').unwrap_or((tag, ""));
    if !Regex::new(RELEASE_VERSION_PATTERN)
        .unwrap()
        .is_match(version)
    {
        return fail(format!(
            "`{tag}` must end in an exact release version X.Y.Z (no -rc suffix, no branch)"
        ));
    }
    let member_provider = tag.split('/').next().unwrap_or_default();
    if member_provider != provider {
        return fail(format!(
            "`{tag}` is under {member_provider}/; every member of this stack must be under {provider}/, as the stack is"
        ));
    }
    if member_dir == dir {
        return fail(format!("`{tag}` is this stack itself"));
    }
    let content = match load_member(tag) {
        Ok(Some(content)) => content,
        Ok(None) => {
            return fail(format!(
                "member tag `{tag}` not found in this catalog; release it first, or run `git fetch --tags`"
            ))
        }
        Err(e) => return fail(e),
    };
    let member: MemberQbm = match serde_yaml::from_str(&content) {
        Ok(member) => member,
        Err(e) => return fail(format!("the qbm.yml at `{tag}` does not parse: {e}")),
    };
    match member.kind.as_deref() {
        Some("ServiceBlueprint") => {}
        other => {
            return fail(format!(
                "`{tag}` is a {}, not a ServiceBlueprint; stacks don't nest",
                other.unwrap_or("manifest with no kind")
            ))
        }
    }
    if !allows_cluster_credentials(member.spec.engine.as_ref()) {
        fail(format!(
            "`{tag}` does not allow `{STACK_CREDENTIALS}` credentials, which a stack runs its members with"
        ));
    }
    Some(Member {
        tag: tag.to_string(),
        spec: member.spec,
    })
}

/// Same rule as q-core's `BlueprintModeValidation` for a chosen mode of `cluster`. A Helm member
/// runs in the cluster and takes no cloud credentials.
fn allows_cluster_credentials(engine: Option<&ValidateEngine>) -> bool {
    let Some(engine) = engine else { return false };
    if engine.type_.as_deref() == Some("helm") {
        return true;
    }
    engine.credentials.as_ref().is_some_and(|c| {
        let allowed = c.allowed_values.as_ref().is_none_or(|values| {
            values.is_empty() || values.iter().any(|v| v == STACK_CREDENTIALS)
        });
        allowed && (c.default.as_deref() == Some(STACK_CREDENTIALS) || c.overridable == Some(true))
    })
}

fn wired_stack_variables(stages: &[StackStage]) -> HashSet<&str> {
    stages
        .iter()
        .flat_map(|stage| {
            let inputs = stage.inputs.iter().flat_map(|inputs| inputs.values());
            let publish = stage
                .publish
                .iter()
                .flat_map(Publish::wires)
                .filter_map(|(_, wire)| wire.as_ref());
            inputs.chain(publish)
        })
        .filter_map(|wire| match wire.get() {
            Ok(WireRef::Input(name)) => Some(name),
            _ => None,
        })
        .collect()
}

struct Stack<'a> {
    dir: &'a str,
    variables: &'a [VarDecl],
    stages: &'a [StackStage],
    /// One per stage: `None` for a Build stage, or a member whose tag failed (already reported).
    members: Vec<Option<Member>>,
}

impl Stack<'_> {
    fn stage_error(&self, at: usize, key: &str, message: &str) -> String {
        format!(
            "{}: stage `{}`: {key}: {message}",
            self.dir, self.stages[at].name
        )
    }

    fn variable(&self, name: &str) -> Option<&VarDecl> {
        self.variables.iter().find(|v| v.name == name)
    }

    /// The output an `{output: <stage>.<output>}` wire at stage `at` reads. `Ok(None)` when that
    /// stage's member failed to load, which is already reported.
    fn output(
        &self,
        at: usize,
        stage: &str,
        output: &str,
    ) -> Result<Option<&MemberOutput>, String> {
        let Some(from) = self.stages.iter().position(|s| s.name == stage) else {
            return Err(format!("`{stage}.{output}` names no stage `{stage}`"));
        };
        if from == at {
            return Err(format!("a stage can't read its own output `{output}`"));
        }
        if from > at {
            return Err(format!(
                "stage `{stage}` runs after this one, so its outputs don't exist yet; wire outputs of earlier stages only"
            ));
        }
        if self.stages[from].source == StageSource::Build {
            return Err(format!(
                "stage `{stage}` is a Build stage and has no outputs"
            ));
        }
        let Some(member) = &self.members[from] else {
            return Ok(None);
        };
        member
            .spec
            .outputs
            .iter()
            .find(|o| o.name == output)
            .map(Some)
            .ok_or_else(|| {
                format!(
                    "member `{}` of stage `{stage}` declares no output `{output}`",
                    member.tag
                )
            })
    }

    fn check_blueprint_stage(&self, at: usize, errors: &mut Vec<String>) {
        let stage = &self.stages[at];
        if stage.publish.is_some() {
            errors.push(self.stage_error(
                at,
                "publish",
                "only a Build stage publishes; a Blueprint stage wires its member's variables in inputs",
            ));
        }
        let Some(member) = &self.members[at] else {
            return;
        };
        let empty = BTreeMap::new();
        let inputs = stage.inputs.as_ref().unwrap_or(&empty);
        for (name, wire) in inputs {
            let key = format!("inputs.{name}");
            let mut fail = |message: String| errors.push(self.stage_error(at, &key, &message));
            let Some(target) = member.spec.variables.iter().find(|v| v.name == *name) else {
                if member
                    .spec
                    .context_variables
                    .iter()
                    .any(|v| v.name == *name)
                {
                    fail(format!(
                        "`{name}` is a context variable of `{}`; q-core fills it, a stack can't wire it",
                        member.tag
                    ));
                } else {
                    fail(format!("member `{}` has no variable `{name}`", member.tag));
                }
                continue;
            };
            match wire.get() {
                Err(e) => fail(e),
                Ok(WireRef::Input(input)) => match self.variable(input) {
                    None => fail(format!("{{input: {input}}} names no variable of spec.variables")),
                    Some(source) => {
                        if var_type(source) != var_type(target) {
                            fail(format!(
                                "stack variable `{input}` is a {} but `{name}` is a {}",
                                var_type(source),
                                var_type(target)
                            ));
                        }
                        if is_sensitive(source) != is_sensitive(target) {
                            fail(format!(
                                "stack variable `{input}` and `{name}` must both be sensitive, or both not"
                            ));
                        }
                    }
                },
                Ok(WireRef::Output { stage, output }) => match self.output(at, stage, output) {
                    Err(e) => fail(e),
                    Ok(Some(out)) if out.sensitive && !is_sensitive(target) => fail(format!(
                        "output `{stage}.{output}` is sensitive, so it can feed a sensitive variable only"
                    )),
                    Ok(_) => {}
                },
                Ok(WireRef::Value(value)) => {
                    if is_sensitive(target) {
                        fail(format!(
                            "a sensitive variable never takes a constant; wire `{name}` from a sensitive stack variable"
                        ));
                    } else if let Some(why) = value_violation(target, value) {
                        fail(format!("value \"{value}\" breaks the member's rule: {why}"));
                    }
                }
            }
        }
        for var in &member.spec.variables {
            let required = var.required == Some(true);
            let has_default = var.default.as_deref().is_some_and(|d| !d.is_empty());
            if required && !has_default && !inputs.contains_key(&var.name) {
                errors.push(self.stage_error(
                    at,
                    "inputs",
                    &format!(
                        "`{}` is required by `{}` and has no default, so the stack must wire it",
                        var.name, member.tag
                    ),
                ));
            }
        }
    }

    fn check_build_stage(&self, at: usize, errors: &mut Vec<String>) {
        let stage = &self.stages[at];
        if stage.tag.is_some() {
            errors.push(self.stage_error(
                at,
                "tag",
                "a Build stage has no tag; its Build comes from the create request's stage_sources",
            ));
        }
        if stage.inputs.is_some() {
            errors.push(self.stage_error(
                at,
                "inputs",
                "a Build stage takes no inputs; nothing is wired into the Build",
            ));
        }
        let Some(publish) = &stage.publish else {
            errors.push(self.stage_error(
                at,
                "publish",
                "a Build stage needs publish: folder, bucket, region and prefix",
            ));
            return;
        };
        for (name, wire) in publish.wires() {
            let key = format!("publish.{name}");
            let Some(wire) = wire else {
                errors.push(self.stage_error(at, &key, "is required"));
                continue;
            };
            let result = wire.get().and_then(|wire| match name {
                "folder" => self.check_folder(wire),
                "prefix" => check_prefix(wire),
                _ => self.check_publish_target(at, wire),
            });
            if let Err(e) = result {
                errors.push(self.stage_error(at, &key, &e));
            }
        }
    }

    fn check_folder(&self, wire: WireRef) -> Result<(), String> {
        let folder_rule = "an absolute path, never /, with no . or .. segment";
        match wire {
            WireRef::Value(value) if Regex::new(FOLDER_PATTERN).unwrap().is_match(value) => Ok(()),
            WireRef::Value(value) => Err(format!(
                "\"{value}\" must be {folder_rule} ({FOLDER_PATTERN})"
            )),
            WireRef::Input(input) => {
                let Some(var) = self.variable(input) else {
                    return Err(format!(
                        "{{input: {input}}} names no variable of spec.variables"
                    ));
                };
                if is_sensitive(var) || var_type(var) != "string" {
                    return Err(format!(
                        "stack variable `{input}` must be a string that isn't sensitive"
                    ));
                }
                if var.pattern.as_deref() != Some(FOLDER_PATTERN) {
                    return Err(format!(
                        "stack variable `{input}` must declare pattern: '{FOLDER_PATTERN}', so its value is {folder_rule}"
                    ));
                }
                Ok(())
            }
            WireRef::Output { .. } => {
                Err("must be a value or a stack variable, never a stage's output".to_string())
            }
        }
    }

    /// The bucket and region come from the stack's own members only, so a caller can't aim the
    /// publisher at another bucket.
    fn check_publish_target(&self, at: usize, wire: WireRef) -> Result<(), String> {
        let WireRef::Output { stage, output } = wire else {
            return Err(
                "must be {output: <stage>.<output>} of an earlier Blueprint stage".to_string(),
            );
        };
        match self.output(at, stage, output)? {
            Some(out) if out.sensitive => Err(format!("output `{stage}.{output}` is sensitive")),
            _ => Ok(()),
        }
    }
}

fn check_prefix(wire: WireRef) -> Result<(), String> {
    match wire {
        WireRef::Value(value) if Regex::new(PREFIX_PATTERN).unwrap().is_match(value) => Ok(()),
        _ => Err(format!(
            "must be a {{value: ...}} matching {PREFIX_PATTERN}: relative, no leading or trailing /"
        )),
    }
}

fn var_type(var: &VarDecl) -> String {
    var.type_
        .as_deref()
        .unwrap_or("string")
        .to_ascii_lowercase()
}

fn is_sensitive(var: &VarDecl) -> bool {
    var.sensitive == Some(true)
}

/// Mirrors q-core's `FieldSchemaValidation.validateValue`, so a stack can't pin a value its
/// member would refuse. JSON's duplicate-key, nesting and size limits stay q-core's, as for defaults.
fn value_violation(var: &VarDecl, value: &str) -> Option<String> {
    let not_allowed = var
        .allowed_values
        .as_ref()
        .is_some_and(|allowed| !allowed.iter().any(|a| a == value));
    match var_type(var).as_str() {
        "bool" if value != "true" && value != "false" => Some("must be true or false".to_string()),
        "bool" => None,
        "number" => {
            let Ok(n) = value.parse::<i64>() else {
                return Some("must be a whole number".to_string());
            };
            if let Some(min) = var.min.filter(|min| (n as f64) < *min) {
                return Some(format!("below min {min}"));
            }
            if let Some(max) = var.max.filter(|max| (n as f64) > *max) {
                return Some(format!("above max {max}"));
            }
            not_allowed.then(|| "not in allowedValues".to_string())
        }
        _ => {
            if var.required == Some(true) && value.is_empty() {
                return Some("a required value cannot be empty".to_string());
            }
            let length = value.chars().count() as u64;
            if let Some(min) = var.min_length.filter(|min| length < *min) {
                return Some(format!("shorter than minLength {min}"));
            }
            if let Some(max) = var.max_length.filter(|max| length > *max) {
                return Some(format!("longer than maxLength {max}"));
            }
            if let Some(pattern) = &var.pattern {
                match Regex::new(&format!("^(?:{pattern})$")) {
                    Ok(re) if !re.is_match(value) => return Some(format!("must match {pattern}")),
                    Ok(_) => {}
                    Err(_) => return Some(format!("its pattern {pattern} doesn't compile")),
                }
            }
            if not_allowed {
                return Some("not in allowedValues".to_string());
            }
            let is_json = var
                .format
                .as_deref()
                .is_some_and(|f| f.trim().eq_ignore_ascii_case("json"));
            let valid_json = if value.trim().is_empty() {
                var.required != Some(true)
            } else {
                serde_json::from_str::<serde_json::Value>(value).is_ok()
            };
            (is_json && !valid_json).then(|| "must be valid JSON".to_string())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{
        allows_cluster_credentials, refuse_anchors_and_aliases, validate_stack, value_violation,
    };
    use crate::{ValidateEngine, ValidateQbm, VarDecl};

    const DIR: &str = "AWS/static-frontend/default";

    // Mirrors the static-frontend stack: a bucket, a distribution reading it, and a site published
    // into it.
    const STACK: &str = r#"
apiVersion: "qovery.com/v1"
kind: StackBlueprint
metadata:
  name: "aws-static-frontend"
  primaryCategory: "Networking & Edge"
  version: "1.0.0"
spec:
  credentials: cluster
  variables:
    - name: "bucket_name"
      type: "string"
      required: true
      pattern: "^[A-Za-z0-9][A-Za-z0-9-]{1,52}[A-Za-z0-9]$"
      minLength: 3
      maxLength: 54
    - name: "site_folder"
      type: "string"
      required: true
      pattern: '^(/\.?[A-Za-z0-9_-][A-Za-z0-9._-]*)+$'
      maxLength: 255
  stages:
    - name: storage
      source: Blueprint
      tag: AWS/s3/default/1.5.0
      inputs:
        bucket_name: {input: bucket_name}
        random_suffix: {value: "true"}
        bucket_policy: {value: "true"}
        allow_cloudfront_read: {value: "true"}
        force_destroy: {value: "true"}
        cloudfront_read_prefix: {value: "site"}
    - name: cdn
      source: Blueprint
      tag: AWS/cloudfront/default/1.3.0
      inputs:
        s3_bucket_name: {output: storage.bucket_name}
        s3_bucket_region: {output: storage.bucket_region}
        s3_origin_path: {value: "/site"}
    - name: site
      source: Build
      publish:
        folder: {input: site_folder}
        bucket: {output: storage.bucket_name}
        region: {output: storage.bucket_region}
        prefix: {value: "site"}
"#;

    const ENGINE: &str = r#"
  engine:
    type: terraform
    provider: AWS
    terraform: {version: "1.9.7"}
    credentials: {default: cluster, allowedValues: [cluster, env], overridable: true}
    backend: {default: qovery}
  contextVariables:
    - {name: region, source: cluster.region, overridable: true}
"#;

    const S3: &str = r#"
  variables:
    - {name: bucket_name, type: string, required: true, pattern: "^[A-Za-z0-9][A-Za-z0-9-]{1,61}[A-Za-z0-9]$", minLength: 3, maxLength: 63}
    - {name: versioning, type: bool, required: false, default: "true"}
    - {name: force_destroy, type: bool, required: false, default: "false"}
    - {name: bucket_policy, type: bool, required: false, default: "true"}
    - {name: allow_cloudfront_read, type: bool, required: false, default: "false"}
    - {name: cloudfront_read_prefix, type: string, required: false, pattern: "^([A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*)?$"}
    - {name: random_suffix, type: bool, required: false, default: "false"}
  outputs:
    - {name: bucket_arn}
    - {name: bucket_name}
    - {name: bucket_region}
    - {name: bucket_regional_domain_name}
"#;

    const CLOUDFRONT: &str = r#"
  variables:
    - {name: origin_domain_name, type: string, required: false}
    - {name: s3_bucket_name, type: string, required: false, pattern: "^([a-z0-9][a-z0-9-]{1,61}[a-z0-9])?$"}
    - {name: s3_bucket_region, type: string, required: false, pattern: "^([a-z]{2}(-gov)?-[a-z]+-[0-9])?$"}
    - {name: s3_origin_path, type: string, required: false, pattern: "^((/[A-Za-z0-9_-]+)+)?$"}
    - {name: spa_fallback, type: bool, required: false, default: "true"}
  outputs:
    - {name: distribution_id}
    - {name: domain_name}
    - {name: url}
"#;

    const KEYS: &str = r#"
  variables:
    - {name: label, type: string, required: false}
    - {name: master_password, type: string, required: false, sensitive: true}
  outputs:
    - {name: endpoint}
    - {name: password, sensitive: true}
"#;

    fn member(kind: &str, engine: &str, spec: &str) -> String {
        format!("apiVersion: qovery.com/v1\nkind: {kind}\nmetadata: {{name: m, version: 1.0.0}}\nspec:{engine}{spec}")
    }

    fn member_at(tag: &str) -> Option<String> {
        let env_only = ENGINE.replace(
            "default: cluster, allowedValues: [cluster, env]",
            "default: env, allowedValues: [env]",
        );
        match tag {
            "AWS/s3/default/1.5.0" => Some(member("ServiceBlueprint", ENGINE, S3)),
            "AWS/cloudfront/default/1.3.0" => Some(member("ServiceBlueprint", ENGINE, CLOUDFRONT)),
            "AWS/keys/default/1.0.0" => Some(member("ServiceBlueprint", ENGINE, KEYS)),
            "AWS/env-only/default/1.0.0" => Some(member("ServiceBlueprint", &env_only, S3)),
            "AWS/nested/default/1.0.0" => Some(member("StackBlueprint", "", "\n  stages: []")),
            "AWS/defaults/default/1.0.0" => Some(member("ServiceBlueprint", ENGINE, DEFAULTS)),
            _ => None,
        }
    }

    fn errors_for(stack: &str) -> Vec<String> {
        let qbm: ValidateQbm = serde_yaml::from_str(stack).expect("test stack should parse");
        let mut errors = Vec::new();
        validate_stack(
            DIR,
            "AWS",
            &qbm.spec.expect("spec"),
            &|tag| Ok(member_at(tag)),
            &mut errors,
        );
        errors
    }

    #[test]
    fn static_frontend_bucket_names_match_the_pinned_s3_rules() {
        let manifest = include_str!("../../../AWS/static-frontend/default/qbm.yml");
        let stack: ValidateQbm = serde_yaml::from_str(manifest).unwrap();
        let spec = stack.spec.unwrap();
        let bucket = spec
            .variables
            .iter()
            .find(|v| v.name == "bucket_name")
            .unwrap();
        for name in [
            "xn--site",
            "XN--site",
            "a-s3alias",
            "site--S3Alias",
            "ab",
            "-site",
            "site-",
            "a_b",
            &"a".repeat(55),
        ] {
            assert!(value_violation(bucket, name).is_some(), "accepted {name}");
        }
        for name in [
            "abc",
            "xn-site",
            "x--site",
            "axn--site",
            "s3alias",
            "site-s3alias2",
            "site-s3alias-more",
            "site-13alias",
            "site-s4alias",
            "site-s3blias",
            "site-s3amias",
            "site-s3aljas",
            "site-s3alibs",
            "site-s3aliat",
            &"a".repeat(54),
        ] {
            assert_eq!(value_violation(bucket, name), None, "rejected {name}");
        }
    }

    // Each case edits the static-frontend fixture once and expects one error line saying why.
    fn assert_refused(cases: &[(&str, &str, &str)]) {
        for (from, to, expected) in cases {
            assert_eq!(
                STACK.matches(from).count(),
                1,
                "{from:?} must match the fixture once"
            );
            let errors = errors_for(&STACK.replacen(from, to, 1));
            assert!(
                errors
                    .iter()
                    .any(|e| e.starts_with(&format!("{DIR}: ")) && e.contains(expected)),
                "{from:?} -> {to:?}: expected {expected:?} in {errors:#?}"
            );
        }
    }

    const DEFAULTS: &str = r#"
  variables:
    - {name: zone, type: string, required: true, default: ""}
    - {name: tier, type: string, required: true, default: "small"}
"#;

    const ADD_VARIABLE: &str = "    - name: ";

    const KEYS_STAGES: &str =
        "    - name: keys\n      source: Blueprint\n      tag: AWS/keys/default/1.0.0\n";

    #[test]
    fn the_static_frontend_stack_passes() {
        let errors = errors_for(STACK);
        assert!(errors.is_empty(), "{errors:#?}");
    }

    #[test]
    fn member_tags_are_exact_releases_of_this_catalog() {
        assert_refused(&[
            ("AWS/s3/default/1.5.0", "AWS/s3/default/1.5.0-pr108.d68cc34-rc", "stage `storage`: tag: `AWS/s3/default/1.5.0-pr108.d68cc34-rc` must end in an exact release version"),
            ("AWS/s3/default/1.5.0", "AWS/s3/default/9.9.9", "stage `storage`: tag: member tag `AWS/s3/default/9.9.9` not found in this catalog; release it first, or run `git fetch --tags`"),
            ("AWS/s3/default/1.5.0", "AWS/s3/default/main", "stage `storage`: tag: `AWS/s3/default/main` must end in an exact release version"),
            ("AWS/s3/default/1.5.0", "AWS/s3/1.5.0", "stage `storage`: tag: tag \"AWS/s3/1.5.0\" must have exactly 4 slash-separated segments"),
            ("AWS/cloudfront/default/1.3.0", "HELM/cloudfront/default/1.3.0", "stage `cdn`: tag: `HELM/cloudfront/default/1.3.0` is under HELM/; every member of this stack must be under AWS/"),
            ("AWS/cloudfront/default/1.3.0", "AWS/static-frontend/default/1.0.0", "stage `cdn`: tag: `AWS/static-frontend/default/1.0.0` is this stack itself"),
            ("      tag: AWS/cloudfront/default/1.3.0\n", "", "stage `cdn`: tag: a Blueprint stage pins its member's release tag"),
        ]);
    }

    #[test]
    fn members_are_service_blueprints_that_run_with_cluster_credentials() {
        assert_refused(&[
            ("AWS/cloudfront/default/1.3.0", "AWS/nested/default/1.0.0", "stage `cdn`: tag: `AWS/nested/default/1.0.0` is a StackBlueprint, not a ServiceBlueprint"),
            ("AWS/s3/default/1.5.0", "AWS/env-only/default/1.0.0", "stage `storage`: tag: `AWS/env-only/default/1.0.0` does not allow `cluster` credentials"),
        ]);
    }

    #[test]
    fn wires_target_declared_member_variables_and_outputs() {
        assert_refused(&[
            ("force_destroy: {value", "force_delete: {value", "stage `storage`: inputs.force_delete: member `AWS/s3/default/1.5.0` has no variable `force_delete`"),
            ("force_destroy: {value: \"true\"}", "region: {value: \"eu-west-3\"}", "stage `storage`: inputs.region: `region` is a context variable of `AWS/s3/default/1.5.0`"),
            ("s3_bucket_region: {output: storage.bucket_region}", "s3_bucket_region: {output: storage.bucket_zone}", "stage `cdn`: inputs.s3_bucket_region: member `AWS/s3/default/1.5.0` of stage `storage` declares no output `bucket_zone`"),
            ("s3_bucket_name: {output: storage.bucket_name}", "s3_bucket_name: {output: bucket.bucket_name}", "stage `cdn`: inputs.s3_bucket_name: `bucket.bucket_name` names no stage `bucket`"),
            ("s3_bucket_name: {output: storage.bucket_name}", "s3_bucket_name: {output: storage}", "stage `cdn`: inputs.s3_bucket_name: output `storage` must be `<stage>.<output>`"),
            ("random_suffix: {value: \"true\"}", "random_suffix: {value: \"true\", input: bucket_name}", "stage `storage`: inputs.random_suffix: set exactly one of input, output or value"),
            ("bucket_name: {input: bucket_name}", "bucket_name: {input: bucket}", "stage `storage`: inputs.bucket_name: {input: bucket} names no variable of spec.variables"),
            ("random_suffix: {value: \"true\"}", "random_suffix: {value: true}", "stage `storage`: inputs.random_suffix: invalid type: boolean `true`, expected a string"),
            ("bucket_name: {input: bucket_name}", "bucket_name: {inptu: bucket_name}", "stage `storage`: inputs.bucket_name: unknown field `inptu`"),
            ("        prefix: {value: \"site\"}", "        prefix: site", "stage `site`: publish.prefix: invalid type: string \"site\""),
        ]);
    }

    #[test]
    fn outputs_come_from_earlier_stages_only() {
        assert_refused(&[
            (
                "cloudfront_read_prefix: {value: \"site\"}",
                "cloudfront_read_prefix: {output: cdn.domain_name}",
                "stage `storage`: inputs.cloudfront_read_prefix: stage `cdn` runs after this one",
            ),
            (
                "s3_origin_path: {value: \"/site\"}",
                "s3_origin_path: {output: cdn.url}",
                "stage `cdn`: inputs.s3_origin_path: a stage can't read its own output `url`",
            ),
        ]);
    }

    #[test]
    fn sensitive_values_stay_sensitive() {
        let two_keys = format!("{KEYS_STAGES}{}      inputs:\n        label: {{output: keys.password}}\n    - name: site\n", KEYS_STAGES.replace("keys\n", "reader\n"));
        let constant = format!("{KEYS_STAGES}      inputs:\n        master_password: {{value: \"hunter2\"}}\n    - name: site\n");
        assert_refused(&[
            ("    - name: site\n", &two_keys, "stage `reader`: inputs.label: output `keys.password` is sensitive, so it can feed a sensitive variable only"),
            ("    - name: site\n", &constant, "stage `keys`: inputs.master_password: a sensitive variable never takes a constant"),
            ("      required: true\n      pattern: \"^[A-Za", "      required: true\n      sensitive: true\n      pattern: \"^[A-Za", "stage `storage`: inputs.bucket_name: stack variable `bucket_name` and `bucket_name` must both be sensitive, or both not"),
        ]);
    }

    #[test]
    fn values_and_inputs_keep_the_member_rules() {
        let spare = "    - name: \"spare\"\n      type: \"string\"\n  stages:";
        assert_refused(&[
            ("cloudfront_read_prefix: {value: \"site\"}", "cloudfront_read_prefix: {value: \"/site\"}", "stage `storage`: inputs.cloudfront_read_prefix: value \"/site\" breaks the member's rule: must match"),
            ("force_destroy: {value: \"true\"}", "force_destroy: {value: \"yes\"}", "stage `storage`: inputs.force_destroy: value \"yes\" breaks the member's rule: must be true or false"),
            ("        bucket_name: {input: bucket_name}\n", "", "stage `storage`: inputs: `bucket_name` is required by `AWS/s3/default/1.5.0` and has no default, so the stack must wire it"),
            ("  stages:", spare, "spec.variables `spare`: no stage uses it"),
            ("  stages:", &format!("{ADD_VARIABLE}\"api_token\"\n  stages:"), "'api_token' name looks sensitive"),
            ("  stages:", &format!("{ADD_VARIABLE}\"spare\"\n      min: 1\n  stages:"), "'spare' min/max can only be used with type: number"),
            ("  stages:", &format!("{ADD_VARIABLE}\"db_secret\"\n      sensitive: true\n      default: \"hunter2\"\n  stages:"), "spec.variables `db_secret`: a sensitive variable has no default"),
            ("random_suffix: {value: \"true\"}", "random_suffix: {input: bucket_name}", "stage `storage`: inputs.random_suffix: stack variable `bucket_name` is a string but `random_suffix` is a bool"),
        ]);
    }

    #[test]
    fn a_stack_has_no_anchors_or_aliases() {
        let refused = |stack: &str| {
            let mut errors = Vec::new();
            let clean = refuse_anchors_and_aliases(DIR, stack, &mut errors);
            assert_eq!(clean, errors.is_empty(), "{errors:#?}");
            errors
        };
        assert!(refused(STACK).is_empty(), "{:#?}", refused(STACK));

        let aliased = STACK
            .replacen("random_suffix: {value", "random_suffix: &yes {value", 1)
            .replacen("bucket_policy: {value: \"true\"}", "bucket_policy: *yes", 1);
        assert_eq!(
            refused(&aliased),
            [format!("{DIR}: qbm.yml line 28, 29: anchors (&name) and aliases (*name) aren't allowed in a StackBlueprint; write each value out")]
        );
        let anchor_only = STACK.replacen("      inputs:\n", "      inputs: &storage-inputs\n", 1);
        assert!(
            refused(&anchor_only)[0].contains("qbm.yml line 26: anchors"),
            "{:#?}",
            refused(&anchor_only)
        );

        let look_alike = r#"
spec:
  credentials: cluster # &not *an alias
  variables:
    - name: a&b*c
      description: "Pick &one or *two"
      pattern: '^[a-z]*x$'
      notes: |
        *bullet* and &amp;
"#;
        assert!(refused(look_alike).is_empty(), "{:#?}", refused(look_alike));
    }

    #[test]
    fn an_empty_default_does_not_count_as_one() {
        let stack = STACK.replacen(
            "    - name: site\n",
            "    - name: defaults\n      source: Blueprint\n      tag: AWS/defaults/default/1.0.0\n    - name: site\n",
            1,
        );
        let errors = errors_for(&stack);
        assert!(
            errors
                .iter()
                .any(|e| e.contains("stage `defaults`: inputs: `zone` is required")),
            "{errors:#?}"
        );
        assert!(!errors.iter().any(|e| e.contains("`tier`")), "{errors:#?}");
    }

    #[test]
    fn a_member_allows_cluster_credentials_as_q_core_decides() {
        let cases = [
            ("type: helm", true),
            ("type: terraform\ncredentials: {default: cluster}", true),
            ("type: terraform\ncredentials: {default: env, allowedValues: [cluster, env], overridable: true}", true),
            ("type: terraform\ncredentials: {default: env, allowedValues: [cluster, env]}", false),
            ("type: terraform\ncredentials: {default: cluster, allowedValues: [env]}", false),
            ("type: terraform", false),
        ];
        for (yaml, allowed) in cases {
            let engine: ValidateEngine =
                serde_yaml::from_str(yaml).expect("test engine should parse");
            assert_eq!(allows_cluster_credentials(Some(&engine)), allowed, "{yaml}");
        }
        assert!(!allows_cluster_credentials(None), "a member with no engine");
    }

    #[test]
    fn a_value_passes_the_member_variable_rule_as_q_core_checks_it() {
        let cases = [
            (
                "{name: n, type: number}",
                "1.5",
                Some("must be a whole number"),
            ),
            (
                "{name: n, type: number}",
                "abc",
                Some("must be a whole number"),
            ),
            ("{name: n, type: number, min: 2}", "1", Some("below min 2")),
            (
                "{name: n, type: number, max: 10}",
                "11",
                Some("above max 10"),
            ),
            ("{name: n, type: number, min: 2, max: 10}", "10", None),
            (
                "{name: n, type: number, allowedValues: ['80', '443']}",
                "8080",
                Some("not in allowedValues"),
            ),
            (
                "{name: n, type: number, allowedValues: ['80', '443']}",
                "443",
                None,
            ),
            (
                "{name: b, type: bool}",
                "True",
                Some("must be true or false"),
            ),
            (
                "{name: s, type: string, required: true}",
                "",
                Some("a required value cannot be empty"),
            ),
            ("{name: s, required: true}", "ok", None),
            ("{name: s, required: false}", "", None),
            (
                "{name: s, minLength: 3}",
                "ab",
                Some("shorter than minLength 3"),
            ),
            (
                "{name: s, maxLength: 3}",
                "abcd",
                Some("longer than maxLength 3"),
            ),
            (
                "{name: s, type: string, minLength: 3, maxLength: 3}",
                "abc",
                None,
            ),
            (
                "{name: s, allowedValues: [gp2, gp3]}",
                "io1",
                Some("not in allowedValues"),
            ),
            ("{name: s, allowedValues: [gp2, gp3]}", "gp3", None),
            (
                "{name: s, pattern: '[a-z]+'}",
                "abc1",
                Some("must match [a-z]+"),
            ),
            (
                "{name: j, format: json}",
                "{\"a\":",
                Some("must be valid JSON"),
            ),
            ("{name: j, format: ' JSON '}", "{\"a\": 1}", None),
            ("{name: j, format: json}", "", None),
            (
                "{name: j, format: json, required: true}",
                " ",
                Some("must be valid JSON"),
            ),
        ];
        for (yaml, value, expected) in cases {
            let var: VarDecl = serde_yaml::from_str(yaml).expect("test variable should parse");
            let violation = value_violation(&var, value);
            match expected {
                Some(why) => assert!(
                    violation.as_deref().is_some_and(|v| v.contains(why)),
                    "{yaml} with {value:?}: expected {why:?}, got {violation:?}"
                ),
                None => assert!(
                    violation.is_none(),
                    "{yaml} with {value:?}: got {violation:?}"
                ),
            }
        }
    }

    #[test]
    fn a_build_stage_only_publishes_into_the_stack() {
        let second_build = format!("{STACK}    - name: site-two\n      source: Build\n      publish: {{folder: {{value: /app}}, bucket: {{output: storage.bucket_name}}, region: {{output: storage.bucket_region}}, prefix: {{value: two}}}}\n");
        let reads_build = format!("{STACK}    - name: after\n      source: Blueprint\n      tag: AWS/keys/default/1.0.0\n      inputs:\n        label: {{output: site.folder}}\n");
        assert_refused(&[
            ("      source: Build\n", "      source: Build\n      inputs:\n        folder: {value: \"/app\"}\n", "stage `site`: inputs: a Build stage takes no inputs"),
            ("      source: Build\n", "      source: Build\n      tag: AWS/s3/default/1.5.0\n", "stage `site`: tag: a Build stage has no tag"),
            ("bucket: {output: storage.bucket_name}", "bucket: {input: bucket_name}", "stage `site`: publish.bucket: must be {output: <stage>.<output>} of an earlier Blueprint stage"),
            ("bucket: {output: storage.bucket_name}", "bucket: {value: \"someone-elses-bucket\"}", "stage `site`: publish.bucket: must be {output: <stage>.<output>}"),
            ("        region: {output: storage.bucket_region}", "        region: {value: \"eu-west-3\"}", "stage `site`: publish.region: must be {output: <stage>.<output>}"),
            ("        prefix: {value: \"site\"}", "        prefix: {value: \"/site\"}", "stage `site`: publish.prefix: must be a {value: ...} matching"),
            ("folder: {input: site_folder}", "folder: {value: \"/\"}", "stage `site`: publish.folder: \"/\" must be an absolute path"),
            ("folder: {input: site_folder}", "folder: {value: \"/a/../b\"}", "stage `site`: publish.folder: \"/a/../b\" must be an absolute path"),
            ("folder: {input: site_folder}", "folder: {value: \"a/b\"}", "stage `site`: publish.folder: \"a/b\" must be an absolute path"),
            ("folder: {input: site_folder}", "folder: {output: storage.bucket_name}", "stage `site`: publish.folder: must be a value or a stack variable"),
            ("'^(/\\.?[A-Za-z0-9_-][A-Za-z0-9._-]*)+$'", "'^/.*$'", "stage `site`: publish.folder: stack variable `site_folder` must declare pattern"),
            ("        prefix: {value: \"site\"}\n", "", "stage `site`: publish.prefix: is required"),
            ("        prefix: {value: \"site\"}\n", "        prefix: {value: \"site\"}\n        env: {input: bucket_name}\n", "stage `site`: publish.env: publish takes folder, bucket, region and prefix only"),
            ("      source: Build\n", "      source: Build\n      inputs: {}\n", "stage `site`: inputs: a Build stage takes no inputs"),
            ("      source: Blueprint\n      tag: AWS/cloudfront", "      source: Blueprint\n      publish: {prefix: {value: x}}\n      tag: AWS/cloudfront", "stage `cdn`: publish: only a Build stage publishes"),
        ]);
        let errors = errors_for(&second_build);
        assert!(
            errors.iter().any(|e| e.contains(
                "stage `site-two`: source: a stack has at most one Build stage, and `site` is one"
            )),
            "{errors:#?}"
        );
        let errors = errors_for(&reads_build);
        assert!(
            errors.iter().any(|e| e.contains(
                "stage `after`: inputs.label: stage `site` is a Build stage and has no outputs"
            )),
            "{errors:#?}"
        );
    }

    #[test]
    fn the_stack_itself_runs_with_cluster_credentials_and_named_stages() {
        let many = format!(
            "{STACK}{}",
            "    - name: extra\n      source: Blueprint\n      tag: AWS/keys/default/1.0.0\n"
                .repeat(8)
        );
        assert_refused(&[
            ("  credentials: cluster\n", "", "spec.credentials is required: set it to `cluster`"),
            ("  credentials: cluster\n", "  credentials: env\n", "spec.credentials is env: set it to `cluster`"),
            ("    - name: cdn\n", "    - name: storage\n", "stage `storage`: name: another stage has it; stage names are unique"),
            ("    - name: cdn\n", "    - name: CDN\n", "stage `CDN`: name: must match"),
            ("  credentials: cluster\n", "  credentials: cluster\n  engine: {type: terraform}\n", "spec.engine: a StackBlueprint has no engine"),
            ("  credentials: cluster\n", "  credentials: cluster\n  contextVariables: [{name: region, source: cluster.region}]\n", "spec.contextVariables: a StackBlueprint declares none"),
            ("      source: Build\n", "      source: Image\n", "stage `site`: unknown variant `Image`, expected `Blueprint` or `Build`"),
        ]);
        let errors = errors_for(&many);
        assert!(
            errors
                .iter()
                .any(|e| e.contains("spec.stages has 11 stages; a stack has 1 to 10")),
            "{errors:#?}"
        );
    }
}
