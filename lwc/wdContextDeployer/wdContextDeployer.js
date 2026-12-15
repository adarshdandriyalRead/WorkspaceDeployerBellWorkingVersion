import { LightningElement, api, track } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import LightningConfirm from "lightning/confirm";
import listDefinitions from "@salesforce/apex/WD_ContextDeployerCtrl.listDefinitions";
import startPairedCheck from "@salesforce/apex/WD_ContextDeployerCtrl.startPairedCheck";
import saveSelection from "@salesforce/apex/WD_ContextDeployerCtrl.saveSelection";
import startApply from "@salesforce/apex/WD_ContextDeployerCtrl.startApply";
import getSession from "@salesforce/apex/WD_WorkspaceDeployerCtrl.getSession";
import listDiffs from "@salesforce/apex/WD_WorkspaceDeployerCtrl.listDiffs";

const ALL_MAPPINGS = "__all__";
const SKIP = "__skip__";
const POLL_MS = 2500;
const RUNNING = ["Comparing", "Deploying"];

const MODES = [
    { value: "create", label: "Create", icon: "utility:add", text: "Copy attributes the target is missing, with tags, mappings and hydration." },
    { value: "modify", label: "Modify", icon: "utility:edit", text: "Align attributes on both orgs whose fields, tags or hydration differ." },
    { value: "delete", label: "Delete", icon: "utility:delete", text: "Remove an attribute's custom mappings and hydration on the target." }
];

const COLUMNS = [
    { label: "Node", fieldName: "node", initialWidth: 150, wrapText: true },
    { label: "Attribute", fieldName: "attribute", initialWidth: 210, wrapText: true },
    { label: "Change", fieldName: "changeType", initialWidth: 95, cellAttributes: { class: { fieldName: "changeClass" } } },
    { label: "What will change", fieldName: "differingFields", wrapText: true },
    { label: "Why held / notes", fieldName: "notes", wrapText: true },
    { label: "Result", fieldName: "resultLabel", initialWidth: 95, cellAttributes: { class: { fieldName: "resultClass" } } },
    { label: "Message", fieldName: "deployMessage", wrapText: true }
];

const same = (a, b) => (a || "").trim().toLowerCase() === (b || "").trim().toLowerCase();

// Order matters: the first matching prefix wins.
const KINDS = [
    { prefix: "Create attribute", kind: "Attribute", icon: "utility:add" },
    { prefix: "Update ", kind: "Fields", icon: "utility:edit" },
    { prefix: "Add tag", kind: "Tag", icon: "utility:topic" },
    { prefix: "Map in", kind: "Mapping", icon: "utility:link" },
    { prefix: "Change input", kind: "Mapping", icon: "utility:link" },
    { prefix: "Hydrate", kind: "Hydration", icon: "utility:hierarchy" },
    { prefix: "Remove", kind: "Remove", icon: "utility:delete" }
];

const KIND_CLASS = {
    Attribute: "ctx-kind_attr",
    Fields: "ctx-kind_fields",
    Tag: "ctx-kind_tag",
    Mapping: "ctx-kind_map",
    Hydration: "ctx-kind_hyd",
    Remove: "ctx-kind_remove"
};

const changeKind = (text) => {
    const hit = KINDS.find((one) => text.startsWith(one.prefix)) || { kind: "Change", icon: "utility:record" };
    return { kind: hit.kind, icon: hit.icon, kindClass: `ctx-kind ${KIND_CLASS[hit.kind] || ""}` };
};

export default class WdContextDeployer extends LightningElement {
    @api sourceId;
    @api targetId;
    @api sourceAlias;
    @api targetAlias;
    @api targetIsProduction = false;

    mode = "create";
    definition;
    targetDefinition;
    mapping = ALL_MAPPINGS;
    targetMapping;
    @track pairs = {};
    @track sourceDefs = [];
    @track targetDefs = [];
    sourceLoadError = "";
    targetLoadError = "";
    editingTarget = false;
    @track rows = [];
    selectedIds = [];
    session;
    busy = false;
    busyLabel = "";
    errorMessage = "";
    showHeld = true;
    confirming = false;
    pollId;
    columns = COLUMNS;

    connectedCallback() {
        this.loadDefinitions();
    }

    disconnectedCallback() {
        this.stopPoll();
    }

    // ---------- mode ----------

    get modeTiles() {
        return MODES.map((m) => ({
            ...m,
            selected: m.value === this.mode,
            className: `ctx-tile${m.value === this.mode ? " ctx-tile_on" : ""}${m.value === "delete" ? " ctx-tile_danger" : ""}`
        }));
    }

    get isDelete() {
        return this.mode === "delete";
    }

    handleModeTile(event) {
        const value = event.currentTarget.dataset.value;
        if (this.busy || value === this.mode) {
            return;
        }
        const wasDelete = this.isDelete;
        this.mode = value;
        this.resetResults();
        if (wasDelete !== this.isDelete) {
            this.definition = undefined;
            this.targetDefinition = undefined;
            this.mapping = ALL_MAPPINGS;
            this.targetMapping = undefined;
            this.pairs = {};
            this.editingTarget = false;
        }
    }

    // ---------- definitions ----------

    get pickerDefs() {
        return this.isDelete ? this.targetDefs : this.sourceDefs;
    }

    get pickerAlias() {
        return this.isDelete ? this.targetAlias : this.sourceAlias;
    }

    get definitionLabel() {
        return this.isDelete ? `Definition on ${this.targetAlias}` : `Source definition on ${this.sourceAlias}`;
    }

    get definitionOptions() {
        return this.toDefOptions(this.pickerDefs);
    }

    get targetDefinitionOptions() {
        return this.toDefOptions(this.targetDefs);
    }

    toDefOptions(defs) {
        return defs.map((row) => ({
            label: row.version ? `${row.developerName} (v${row.version})` : row.developerName,
            value: row.developerName
        }));
    }

    get srcDef() {
        return this.pickerDefs.find((row) => row.developerName === this.definition);
    }

    get tgtDef() {
        if (this.isDelete) {
            return this.srcDef;
        }
        return this.targetDefs.find((row) => row.developerName === this.targetDefinition);
    }

    get definitionMatched() {
        return !this.isDelete && Boolean(this.definition) && same(this.definition, this.targetDefinition);
    }

    get definitionMissingOnTarget() {
        return (
            !this.isDelete &&
            Boolean(this.definition) &&
            !this.targetDefs.some((row) => same(row.developerName, this.definition))
        );
    }

    get showTargetDefinitionPicker() {
        return !this.isDelete && Boolean(this.definition) && (this.editingTarget || !this.definitionMatched);
    }

    get targetDefinitionNeeded() {
        return !this.isDelete && Boolean(this.definition) && !this.targetDefinition;
    }

    get targetDefinitionHelp() {
        if (this.definitionMissingOnTarget) {
            return `${this.definition} isn't active on ${this.targetAlias}. Pick the definition to deploy into.`;
        }
        return `Attributes are matched by node and attribute title, so the target definition can have another name.`;
    }

    get targetVersionLabel() {
        const t = this.tgtDef;
        return t && t.version ? `v${t.version}` : "";
    }

    get sourceVersionLabel() {
        const s = this.srcDef;
        return s && s.version ? `v${s.version}` : "";
    }

    async loadDefinitions() {
        this.errorMessage = "";
        if (!this.sourceId || !this.targetId) {
            this.errorMessage = "Select a source and target org first.";
            return;
        }
        this.busy = true;
        this.busyLabel = `Loading context definitions from ${this.sourceAlias} and ${this.targetAlias}…`;
        const [src, tgt] = await Promise.allSettled([
            listDefinitions({ connectionId: this.sourceId }),
            listDefinitions({ connectionId: this.targetId })
        ]);
        this.sourceDefs = src.status === "fulfilled" ? src.value || [] : [];
        this.targetDefs = tgt.status === "fulfilled" ? tgt.value || [] : [];
        this.sourceLoadError = src.status === "rejected" ? `Could not load definitions from ${this.sourceAlias}: ${this.err(src.reason)}` : "";
        this.targetLoadError = tgt.status === "rejected" ? `Could not load definitions from ${this.targetAlias}: ${this.err(tgt.reason)}` : "";
        this.busy = false;
    }

    get loadErrors() {
        const out = [];
        if (this.targetLoadError) {
            out.push(this.targetLoadError);
        }
        if (this.sourceLoadError && !this.isDelete) {
            out.push(this.sourceLoadError);
        }
        if (!this.busy && !out.length && !this.pickerDefs.length) {
            out.push(`${this.pickerAlias} has no active context definition.`);
        }
        return out.join(" ");
    }

    handleDefinition(event) {
        this.definition = event.detail.value;
        this.mapping = ALL_MAPPINGS;
        this.editingTarget = false;
        if (!this.isDelete) {
            const match = this.targetDefs.find((row) => same(row.developerName, this.definition));
            this.targetDefinition = match ? match.developerName : undefined;
        }
        this.autoPair();
        this.resetResults();
    }

    handleTargetDefinition(event) {
        this.targetDefinition = event.detail.value;
        this.autoPair();
        this.resetResults();
    }

    toggleEditTarget() {
        this.editingTarget = !this.editingTarget;
    }

    // ---------- mappings ----------

    get mappingOptions() {
        const options = [{ label: "All active mappings", value: ALL_MAPPINGS }];
        const current = this.srcDef;
        if (current) {
            (current.mappings || []).forEach((title) => {
                options.push({ label: title === current.defaultMapping ? `${title} (default)` : title, value: title });
            });
        }
        return options;
    }

    get isAllMappings() {
        return this.mapping === ALL_MAPPINGS;
    }

    get mappingDisabled() {
        return this.busy || !this.definition;
    }

    get targetMappingOptions() {
        const t = this.tgtDef;
        return (t ? t.mappings || [] : []).map((title) => ({
            label: title === t.defaultMapping ? `${title} (default)` : title,
            value: title
        }));
    }

    guessTarget(title) {
        const t = this.tgtDef;
        if (!t) {
            return "";
        }
        const hit = (t.mappings || []).find((m) => same(m, title));
        return hit || "";
    }

    autoPair() {
        const s = this.srcDef;
        const next = {};
        if (s && !this.isDelete) {
            (s.mappings || []).forEach((title) => {
                next[title] = this.guessTarget(title);
            });
        }
        this.pairs = next;
        this.targetMapping = this.isAllMappings ? undefined : this.guessTarget(this.mapping) || undefined;
    }

    handleMapping(event) {
        this.mapping = event.detail.value;
        this.targetMapping = this.isAllMappings ? undefined : this.guessTarget(this.mapping) || undefined;
        this.resetResults();
    }

    handleTargetMapping(event) {
        this.targetMapping = event.detail.value;
        this.resetResults();
    }

    handlePair(event) {
        const source = event.target.dataset.source;
        this.pairs = { ...this.pairs, [source]: event.detail.value };
        this.resetResults();
    }

    get showMappingPairing() {
        return !this.isDelete && Boolean(this.definition) && Boolean(this.targetDefinition);
    }

    get pairRows() {
        const s = this.srcDef;
        if (!s) {
            return [];
        }
        const options = [...this.targetMappingOptions, { label: "Skip: don't deploy this mapping", value: SKIP }];
        const counts = {};
        Object.values(this.pairs).forEach((v) => {
            if (v && v !== SKIP) {
                counts[v.toLowerCase()] = (counts[v.toLowerCase()] || 0) + 1;
            }
        });
        return (s.mappings || []).map((title) => {
            const value = this.pairs[title] || "";
            let status = "match";
            let badge = "Same name";
            if (!value) {
                status = "need";
                badge = "Pick target";
            } else if (value === SKIP) {
                status = "skip";
                badge = "Skipped";
            } else if (counts[value.toLowerCase()] > 1) {
                status = "dup";
                badge = "Used twice";
            } else if (!same(value, title)) {
                status = "picked";
                badge = "Paired";
            }
            return {
                source: title,
                isDefault: title === s.defaultMapping,
                value,
                options,
                status,
                badge,
                rowClass: `ctx-pair ctx-pair_${status}`,
                badgeClass: `ctx-badge ctx-badge_${status}`
            };
        });
    }

    get pairsNeedingChoice() {
        return this.pairRows.filter((row) => row.status === "need" || row.status === "dup").length;
    }

    get allPairsSkipped() {
        const rows = this.pairRows;
        return rows.length > 0 && rows.every((row) => row.value === SKIP);
    }

    get mappingsAllMatch() {
        if (this.isAllMappings) {
            return this.pairRows.every((row) => row.status === "match");
        }
        return Boolean(this.targetMapping) && same(this.targetMapping, this.mapping);
    }

    get autoMatched() {
        return this.definitionMatched && this.mappingsAllMatch && !this.editingTarget;
    }

    get autoMatchedText() {
        const count = this.isAllMappings ? (this.srcDef && this.srcDef.mappings ? this.srcDef.mappings.length : 0) : 1;
        return `${this.definition} and ${count === 1 ? "its mapping" : `all ${count} mappings`} have the same names on ${this.targetAlias}.`;
    }

    get showPairingEditor() {
        return this.showMappingPairing && !this.autoMatched;
    }

    get singleMappingNeedsChoice() {
        return !this.isAllMappings && this.showMappingPairing && !this.targetMapping;
    }

    get attentionText() {
        if (this.isDelete || !this.definition) {
            return "";
        }
        if (!this.targetDefinition) {
            return `Pick the target definition on ${this.targetAlias}.`;
        }
        if (this.singleMappingNeedsChoice) {
            return `${this.mapping} isn't on ${this.targetDefinition}. Pick the target mapping.`;
        }
        if (this.isAllMappings && this.pairsNeedingChoice) {
            return `${this.pairsNeedingChoice} mapping(s) need a target mapping (or Skip).`;
        }
        if (this.isAllMappings && this.allPairsSkipped) {
            return "Every mapping is skipped. Pair at least one.";
        }
        return "";
    }

    get checkDisabled() {
        return this.busy || !this.definition || Boolean(this.attentionText);
    }

    get stepTwoClass() {
        return `ctx-card${this.targetDefinitionNeeded ? " ctx-card_attn" : ""}`;
    }

    get stepThreeClass() {
        return `ctx-card${!this.isDelete && this.attentionText && this.targetDefinition ? " ctx-card_attn" : ""}`;
    }

    // ---------- results ----------

    get hasSession() {
        return Boolean(this.session) && !RUNNING.includes(this.session.status) && this.session.status !== "New";
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get visibleRows() {
        return this.showHeld ? this.rows : this.rows.filter((row) => !row.held);
    }

    get selectedCount() {
        return this.selectedIds.length;
    }

    get selectedRows() {
        const wanted = new Set(this.selectedIds);
        return this.rows.filter((row) => wanted.has(row.id));
    }

    get reviewRows() {
        return this.selectedRows.map((row) => {
            const lines = String(row.differingFields || "")
                .split("\n")
                .map((text) => text.trim())
                .filter((text) => text)
                .map((text, index) => ({ key: `${row.id}-${index}`, text, ...changeKind(text) }));
            return {
                ...row,
                lines,
                lineCount: lines.length,
                cardClass: this.isDelete ? "ctx-rv ctx-rv_delete" : "ctx-rv"
            };
        });
    }

    get reviewTotals() {
        const counts = {};
        this.reviewRows.forEach((row) =>
            row.lines.forEach((line) => {
                counts[line.kind] = (counts[line.kind] || 0) + 1;
            })
        );
        const nodes = new Set(this.selectedRows.map((row) => row.node));
        return {
            attributes: this.selectedRows.length,
            nodes: nodes.size,
            kinds: Object.keys(counts).map((kind) => ({ kind, count: counts[kind], className: `ctx-kind ${KIND_CLASS[kind] || ""}` }))
        };
    }

    get reviewDisabled() {
        return this.busy || this.selectedIds.length === 0;
    }

    get reviewLabel() {
        const verb = this.isDelete ? "Review delete" : "Review deploy";
        return `${verb} (${this.selectedIds.length})`;
    }

    get confirmLabel() {
        return this.isDelete ? `Delete on ${this.targetAlias}` : `Deploy to ${this.targetAlias}`;
    }

    get confirmVariant() {
        return this.isDelete ? "destructive" : "brand";
    }

    get confirmWarning() {
        if (this.isDelete) {
            return `This deletes the custom mappings and hydration rows of ${this.selectedIds.length} attribute(s) on ${this.targetAlias}. The attributes and tags stay. Rules that read these attributes fail with "missing mapping" until they are mapped again.`;
        }
        return `This writes ${this.selectedIds.length} attribute(s) to ${this.targetDefinition} on ${this.targetAlias} only. ${this.sourceAlias} is read, never changed. Deploy re-reads both orgs first, so it uses the target as it is now.`;
    }

    get confirmPairing() {
        if (this.isDelete) {
            return "";
        }
        const parts = [];
        if (!same(this.definition, this.targetDefinition)) {
            parts.push(`${this.definition} → ${this.targetDefinition}`);
        }
        if (this.isAllMappings) {
            this.pairRows
                .filter((row) => row.value && !same(row.value, row.source))
                .forEach((row) => parts.push(`${row.source} → ${row.value === SKIP ? "skipped" : row.value}`));
        } else if (!same(this.mapping, this.targetMapping)) {
            parts.push(`${this.mapping} → ${this.targetMapping}`);
        }
        return parts.join(" · ");
    }

    get summary() {
        return this.session ? this.session.resultSummary : "";
    }

    get errorText() {
        return this.errorMessage || (this.session && this.session.status === "Error" ? this.session.errorMessage : "");
    }

    get statTiles() {
        const s = this.session || {};
        const changeLabel = this.mode === "create" ? "Missing on target" : this.isDelete ? "With custom mappings" : "Different on target";
        const changeValue = this.mode === "create" ? s.createCount : s.updateCount;
        return [
            { key: "change", value: changeValue || 0, label: changeLabel, className: `ctx-stat ${this.isDelete ? "ctx-stat_danger" : "ctx-stat_go"}` },
            { key: "hold", value: s.skipCount || 0, label: "On hold", className: "ctx-stat ctx-stat_hold" },
            { key: "ticked", value: this.selectedIds.length, label: "Ticked", className: "ctx-stat ctx-stat_tick" }
        ];
    }

    get emptyMessage() {
        const def = this.isDelete ? this.definition : this.targetDefinition;
        if (this.isDelete) {
            return `No attribute in ${def} has custom mappings on ${this.targetAlias}.`;
        }
        return this.mode === "create"
            ? `${this.targetAlias} already has every custom attribute of ${this.definition}.`
            : `Every attribute of ${this.definition} that is on both orgs already matches.`;
    }

    handleShowHeld(event) {
        this.showHeld = event.target.checked;
    }

    resetResults() {
        this.stopPoll();
        this.session = undefined;
        this.rows = [];
        this.selectedIds = [];
        this.confirming = false;
        this.errorMessage = "";
    }

    mappingPairsPayload() {
        if (this.isDelete || !this.isAllMappings) {
            return null;
        }
        const out = {};
        Object.keys(this.pairs).forEach((title) => {
            const value = this.pairs[title];
            out[title] = value === SKIP ? "" : value;
        });
        return out;
    }

    async handleCheck() {
        this.resetResults();
        this.busy = true;
        this.busyLabel = this.isDelete
            ? `Reading ${this.definition} on ${this.targetAlias}…`
            : `Reading ${this.definition} on ${this.sourceAlias} and ${this.targetDefinition} on ${this.targetAlias}…`;
        try {
            this.session = await startPairedCheck({
                sourceConnectionId: this.sourceId,
                targetConnectionId: this.targetId,
                mode: this.mode,
                definition: this.definition,
                mapping: this.isAllMappings ? null : this.mapping,
                targetDefinition: this.isDelete ? null : this.targetDefinition,
                targetMapping: this.isDelete || this.isAllMappings ? null : this.targetMapping,
                mappingPairs: this.mappingPairsPayload()
            });
            this.startPoll();
        } catch (e) {
            this.busy = false;
            this.errorMessage = this.err(e);
        }
    }

    handleRowSelection(event) {
        const picked = event.detail.selectedRows || [];
        const allowed = picked.filter((row) => !row.held && !row.applied);
        if (allowed.length !== picked.length) {
            this.toast("Some rows can't be ticked", "Held rows and rows already applied stay unticked.", "warning");
        }
        this.selectedIds = allowed.map((row) => row.id);
    }

    selectAll() {
        this.selectedIds = this.rows.filter((row) => !row.held && !row.applied).map((row) => row.id);
    }

    clearSelection() {
        this.selectedIds = [];
    }

    openReview() {
        this.confirming = true;
    }

    backFromReview() {
        this.confirming = false;
    }

    async confirmApply() {
        if (this.targetIsProduction) {
            const ok = await LightningConfirm.open({
                label: "Deploying to production",
                message:
                    "You are about to " + (this.isDelete ? "delete the ticked rows" : "deploy the ticked rows") + " on " +
                    this.targetAlias + ", which is a production org. Confirm to continue.",
                theme: "warning"
            });
            if (!ok) {
                return;
            }
        }
        this.busy = true;
        this.busyLabel = this.isDelete ? `Deleting on ${this.targetAlias}…` : `Deploying to ${this.targetAlias}…`;
        try {
            await saveSelection({ sessionId: this.session.id, itemIds: this.selectedIds });
            this.session = await startApply({ sessionId: this.session.id });
            this.confirming = false;
            this.startPoll();
        } catch (e) {
            this.busy = false;
            this.errorMessage = this.err(e);
        }
    }

    startPoll() {
        this.stopPoll();
        // eslint-disable-next-line @lwc/lwc/no-async-operation
        this.pollId = window.setInterval(() => {
            this.refresh();
        }, POLL_MS);
    }

    stopPoll() {
        if (this.pollId) {
            window.clearInterval(this.pollId);
            this.pollId = undefined;
        }
    }

    async refresh() {
        if (!this.session) {
            this.stopPoll();
            return;
        }
        try {
            const view = await getSession({ sessionId: this.session.id });
            const wasDeploying = this.session.status === "Deploying";
            this.session = view;
            if (RUNNING.includes(view.status)) {
                return;
            }
            this.stopPoll();
            await this.loadRows();
            this.busy = false;
            if (wasDeploying) {
                this.toast(
                    view.status === "Done" ? "Context deploy finished" : "Context deploy finished with errors",
                    view.resultSummary,
                    view.status === "Done" ? "success" : "error"
                );
            }
        } catch (e) {
            this.stopPoll();
            this.busy = false;
            this.errorMessage = this.err(e);
        }
    }

    async loadRows() {
        const diffs = (await listDiffs({ sessionId: this.session.id })) || [];
        this.rows = diffs.map((row) => {
            const held = row.changeType === "HOLD";
            const applied = ["Created", "Updated", "Deleted"].includes(row.deployStatus);
            return {
                ...row,
                node: row.swimlane,
                attribute: row.recordName,
                held,
                applied,
                changeClass: this.changeClass(row.changeType),
                resultLabel: row.deployStatus === "Pending" ? "" : row.deployStatus,
                resultClass: row.deployStatus === "Error" ? "slds-text-color_error" : applied ? "slds-text-color_success" : ""
            };
        });
        this.selectedIds = this.rows.filter((row) => row.selected && !row.held && !row.applied).map((row) => row.id);
    }

    changeClass(change) {
        if (change === "HOLD") {
            return "slds-text-color_weak";
        }
        if (change === "DELETE") {
            return "slds-text-color_error";
        }
        return "slds-text-color_success";
    }

    close() {
        this.stopPoll();
        this.dispatchEvent(new CustomEvent("close"));
    }

    toast(title, message, variant) {
        this.dispatchEvent(new ShowToastEvent({ title, message, variant, mode: "dismissable" }));
    }

    err(e) {
        if (!e) {
            return "";
        }
        if (e.body && e.body.message) {
            return e.body.message;
        }
        if (e.body && e.body.pageErrors && e.body.pageErrors.length) {
            return e.body.pageErrors[0].message;
        }
        return e.message || String(e);
    }
}