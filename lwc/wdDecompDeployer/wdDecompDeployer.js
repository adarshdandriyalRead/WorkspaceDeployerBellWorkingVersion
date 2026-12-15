import { LightningElement, api, track } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import LightningConfirm from "lightning/confirm";
import startCheck from "@salesforce/apex/WD_DecompDeployerCtrl.startCheck";
import saveChoices from "@salesforce/apex/WD_DecompDeployerCtrl.saveChoices";
import listParts from "@salesforce/apex/WD_DecompDeployerCtrl.listParts";
import startApply from "@salesforce/apex/WD_DecompDeployerCtrl.startApply";
import getSession from "@salesforce/apex/WD_WorkspaceDeployerCtrl.getSession";
import listDiffs from "@salesforce/apex/WD_WorkspaceDeployerCtrl.listDiffs";

const POLL_MS = 2500;
const RUNNING = ["Comparing", "Deploying"];
const APPLIED = ["Created", "Updated", "Deleted"];
const RULE_PART = "rule";
const CONDITION_PART = "condition";
const ENRICHMENT_GROUP = "Enrichment rules";

const MODES = [
    { value: "create", label: "Create", icon: "utility:add", text: "Copy rules the target is missing, with their enrichment rules and condition." },
    { value: "modify", label: "Modify", icon: "utility:edit", text: "Align rules on both orgs whose fields, condition or enrichment rules differ." },
    { value: "delete", label: "Delete", icon: "utility:delete", text: "Remove rules and their enrichment rules from the target." }
];

const COLUMNS = [
    { label: "Source → Destination", fieldName: "swimlane", initialWidth: 220, wrapText: true },
    { label: "Rule", fieldName: "recordName", initialWidth: 220, wrapText: true },
    { label: "Change", fieldName: "changeType", initialWidth: 95, cellAttributes: { class: { fieldName: "changeClass" } } },
    {
        label: "Parts",
        type: "button",
        initialWidth: 130,
        typeAttributes: { label: { fieldName: "partsLabel" }, name: "parts", variant: "base", disabled: { fieldName: "partsDisabled" } }
    },
    { label: "What will change", fieldName: "differingFields", wrapText: true },
    { label: "Why held / notes", fieldName: "notes", wrapText: true },
    { label: "Result", fieldName: "resultLabel", initialWidth: 95, cellAttributes: { class: { fieldName: "resultClass" } } },
    { label: "Message", fieldName: "deployMessage", wrapText: true }
];

export default class WdDecompDeployer extends LightningElement {
    @api sourceId;
    @api targetId;
    @api sourceAlias;
    @api targetAlias;
    @api targetIsProduction = false;

    mode = "create";
    @track rows = [];
    selectedIds = [];
    session;
    busy = false;
    busyLabel = "";
    errorMessage = "";
    showHeld = true;
    filterText = "";
    confirming = false;
    pollId;
    columns = COLUMNS;
    partsByRow = {};
    offByRow = {};
    partsRowId;
    warnAck = false;

    disconnectedCallback() {
        this.stopPoll();
    }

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

    get stepTwoText() {
        if (this.isDelete) {
            return `Lists every decomposition rule on ${this.targetAlias}. Tick the ones to delete.`;
        }
        if (this.mode === "create") {
            return `Lists the rules on ${this.sourceAlias} that ${this.targetAlias} is missing. Rules match by Global Key, then by name, source, destination and priority.`;
        }
        return `Lists the rules on both orgs that differ, with each difference. Target-only enrichment rules are reported, not removed.`;
    }

    handleModeTile(event) {
        const value = event.currentTarget.dataset.value;
        if (this.busy || value === this.mode) {
            return;
        }
        this.mode = value;
        this.resetResults();
    }

    // ---------- results ----------

    get hasSession() {
        return Boolean(this.session) && !RUNNING.includes(this.session.status) && this.session.status !== "New";
    }

    get hasRows() {
        return this.rows.length > 0;
    }

    get visibleRows() {
        const needle = (this.filterText || "").trim().toLowerCase();
        return this.rows
            .filter((row) => (this.showHeld || !row.held) && (!needle || row.searchText.includes(needle)))
            .map((row) => ({ ...row, ...this.partsBadge(row), differingFields: this.chosenChanges(row) }));
    }

    get selectedRows() {
        const wanted = new Set(this.selectedIds);
        return this.rows.filter((row) => wanted.has(row.id)).map((row) => this.reviewRow(row));
    }

    get reviewDisabled() {
        return this.busy || this.selectedIds.length === 0;
    }

    // ---------- parts ----------

    partsOf(rowId) {
        return this.partsByRow[rowId] || [];
    }

    // A locked part always goes; in Delete mode a ticked rule takes every enrichment rule with it.
    partOn(rowId, part) {
        const off = this.offByRow[rowId] || [];
        if (part.locked) {
            return true;
        }
        if (part.followsRule && !off.includes(RULE_PART) && this.partsOf(rowId).some((p) => p.id === RULE_PART)) {
            return true;
        }
        return !off.includes(part.id);
    }

    partForced(rowId, part) {
        return part.locked || (part.followsRule && this.partOn(rowId, { id: RULE_PART }) && this.partsOf(rowId).some((p) => p.id === RULE_PART));
    }

    skippedParts(rowId) {
        return this.partsOf(rowId).filter((part) => !this.partOn(rowId, part));
    }

    partsBadge(row) {
        const parts = this.partsOf(row.id);
        if (!parts.length || row.held || row.applied) {
            return { partsLabel: parts.length ? `${parts.length} parts` : "—", partsDisabled: true };
        }
        const on = parts.filter((part) => this.partOn(row.id, part)).length;
        return { partsLabel: on === parts.length ? `All ${on} parts` : `${on} of ${parts.length} parts`, partsDisabled: false };
    }

    // Only the ticked parts, one per line; rows without parts keep the check text.
    chosenChanges(row) {
        const parts = this.partsOf(row.id);
        if (!parts.length || row.held || row.applied) {
            return row.differingFields;
        }
        const on = parts.filter((part) => this.partOn(row.id, part));
        return on.length ? on.map((part) => part.label + (part.detail ? `: ${part.detail}` : "")).join("\n") : "Nothing ticked";
    }

    reviewRow(row) {
        const parts = this.partsOf(row.id);
        const skipped = this.skippedParts(row.id);
        const chosen = parts.filter((part) => this.partOn(row.id, part));
        const warnings = skipped.filter((part) => part.warning).map((part) => part.warning);
        const view = (part) => ({ key: part.id, label: part.label, detail: part.detail, groupName: part.groupName });
        return {
            ...row,
            hasParts: parts.length > 0,
            chosenParts: chosen.map(view),
            chosenCount: chosen.length,
            skippedParts: skipped.map(view),
            skippedCount: skipped.length,
            partsCount: parts.length,
            hasSkipped: skipped.length > 0,
            hasChosen: chosen.length > 0,
            reviewClass: "ctx-rv" + (warnings.length ? " ctx-rv_warn" : "") + (parts.length > 0 && !chosen.length ? " ctx-rv_empty" : ""),
            warningText: warnings.join(" "),
            hasWarning: warnings.length > 0,
            nothingTicked: parts.length > 0 && skipped.length === parts.length
        };
    }

    get reviewTotals() {
        const rows = this.selectedRows;
        const chosen = rows.reduce((sum, row) => sum + row.chosenCount, 0);
        const skipped = rows.reduce((sum, row) => sum + row.skippedCount, 0);
        return { rules: rows.length, chosen, skipped, hasSkipped: skipped > 0 };
    }

    get partsPanel() {
        const row = this.partsRowId && this.rows.find((r) => r.id === this.partsRowId);
        if (!row) {
            return null;
        }
        const groups = [];
        this.partsOf(row.id).forEach((part) => {
            let group = groups.find((g) => g.name === part.groupName);
            if (!group) {
                group = { name: part.groupName, parts: [] };
                groups.push(group);
            }
            const on = this.partOn(row.id, part);
            const forced = this.partForced(row.id, part);
            group.parts.push({
                ...part,
                checked: on,
                disabled: forced || this.busy,
                hint: part.locked ? "Always deployed" : forced ? "Goes with the rule" : "",
                showWarning: Boolean(part.warning) && !on
            });
        });
        return { title: `${row.recordName} · ${row.swimlane}`, groups };
    }

    handleRowAction(event) {
        if (event.detail.action.name === "parts") {
            this.partsRowId = event.detail.row.id;
        }
    }

    closeParts() {
        this.partsRowId = undefined;
    }

    setOff(rowId, ids) {
        this.offByRow = { ...this.offByRow, [rowId]: [...new Set(ids)] };
    }

    handlePartToggle(event) {
        const id = event.target.dataset.id;
        const off = (this.offByRow[this.partsRowId] || []).filter((one) => one !== id);
        this.setOff(this.partsRowId, event.target.checked ? off : [...off, id]);
        this.warnAck = false;
    }

    tickAllParts() {
        this.setOff(this.partsRowId, []);
    }

    // Bulk choices apply to the ticked rows only.
    handlePartsMenu(event) {
        const choice = event.detail.value;
        let changed = 0;
        this.selectedIds.forEach((rowId) => {
            const parts = this.partsOf(rowId);
            const next = this.bulkOff(choice, parts, this.offByRow[rowId] || []);
            if (next) {
                this.setOff(rowId, next);
                changed++;
            }
        });
        this.warnAck = false;
        const skippedRows = this.selectedIds.length - changed;
        this.toast(
            "Parts updated",
            `${changed} ticked row(s) changed.` + (skippedRows ? ` ${skippedRows} row(s) have no matching part and were left as they are.` : ""),
            changed ? "success" : "info"
        );
    }

    bulkOff(choice, parts, off) {
        if (choice === "all") {
            return parts.length ? [] : null;
        }
        if (choice === "skipCondition") {
            const cond = parts.find((part) => part.id === CONDITION_PART && !part.locked);
            return cond ? [...off, cond.id] : null;
        }
        const enrichment = parts.filter((part) => part.groupName === ENRICHMENT_GROUP);
        const others = parts.filter((part) => part.groupName !== ENRICHMENT_GROUP);
        if (!enrichment.length || others.some((part) => part.locked)) {
            return null;
        }
        return others.map((part) => part.id);
    }

    get hasWarnings() {
        return this.selectedRows.some((row) => row.hasWarning);
    }

    get emptyPartRows() {
        return this.selectedRows.filter((row) => row.nothingTicked).map((row) => row.recordName).join(", ");
    }

    get confirmDisabled() {
        return this.busy || Boolean(this.emptyPartRows) || (this.hasWarnings && !this.warnAck);
    }

    handleWarnAck(event) {
        this.warnAck = event.target.checked;
    }

    skippedJson() {
        const out = {};
        this.selectedIds.forEach((rowId) => {
            const off = this.skippedParts(rowId).map((part) => part.id);
            if (off.length) {
                out[rowId] = off;
            }
        });
        return JSON.stringify(out);
    }

    get reviewLabel() {
        return `${this.isDelete ? "Next: review delete" : "Next: review deploy"} (${this.selectedIds.length})`;
    }

    get confirmLabel() {
        return this.isDelete ? `Delete on ${this.targetAlias}` : `Deploy to ${this.targetAlias}`;
    }

    get confirmVariant() {
        return this.isDelete ? "destructive" : "brand";
    }

    get confirmWarning() {
        const count = this.selectedIds.length;
        if (this.isDelete) {
            return `This deletes ${count} decomposition rule(s) and their enrichment rules on ${this.targetAlias}. Orders that need these rules stop decomposing into those products. It cannot be undone from this app.`;
        }
        return `This writes ${count} decomposition rule(s) to ${this.targetAlias} only. ${this.sourceAlias} is read, never changed. Deploy re-reads both orgs first, so it uses the target as it is now. A new rule whose condition does not compile is removed again.`;
    }

    get summary() {
        return this.session ? this.session.resultSummary : "";
    }

    get errorText() {
        return this.errorMessage || (this.session && this.session.status === "Error" ? this.session.errorMessage : "");
    }

    get statTiles() {
        const s = this.session || {};
        const changeLabel = this.mode === "create" ? "Missing on target" : this.isDelete ? "On target" : "Different on target";
        const changeValue = this.mode === "create" ? s.createCount : s.updateCount;
        return [
            { key: "change", value: changeValue || 0, label: changeLabel, className: `ctx-stat ${this.isDelete ? "ctx-stat_danger" : "ctx-stat_go"}` },
            { key: "hold", value: s.skipCount || 0, label: "On hold", className: "ctx-stat ctx-stat_hold" },
            { key: "ticked", value: this.selectedIds.length, label: "Ticked", className: "ctx-stat ctx-stat_tick" }
        ];
    }

    get emptyMessage() {
        if (this.isDelete) {
            return `${this.targetAlias} has no product decomposition rule.`;
        }
        return this.mode === "create"
            ? `${this.targetAlias} already has every decomposition rule of ${this.sourceAlias}.`
            : `Every decomposition rule that is on both orgs already matches.`;
    }

    handleShowHeld(event) {
        this.showHeld = event.target.checked;
    }

    handleFilter(event) {
        this.filterText = event.target.value;
    }

    resetResults() {
        this.stopPoll();
        this.session = undefined;
        this.rows = [];
        this.selectedIds = [];
        this.confirming = false;
        this.errorMessage = "";
        this.filterText = "";
        this.partsByRow = {};
        this.offByRow = {};
        this.partsRowId = undefined;
        this.warnAck = false;
    }

    async handleCheck() {
        this.resetResults();
        this.busy = true;
        this.busyLabel = this.isDelete
            ? `Reading decomposition rules on ${this.targetAlias}…`
            : `Reading decomposition rules on ${this.sourceAlias} and ${this.targetAlias}…`;
        try {
            this.session = await startCheck({
                sourceConnectionId: this.sourceId,
                targetConnectionId: this.targetId,
                mode: this.mode
            });
            this.startPoll();
        } catch (e) {
            this.busy = false;
            this.errorMessage = this.err(e);
        }
    }

    // The table only reports what is on screen, so ticks on rows hidden by the filter are kept.
    handleRowSelection(event) {
        const picked = event.detail.selectedRows || [];
        const allowed = picked.filter((row) => !row.held && !row.applied);
        if (allowed.length !== picked.length) {
            this.toast("Some rows can't be ticked", "Held rows and rows already applied stay unticked.", "warning");
        }
        const visible = new Set(this.visibleRows.map((row) => row.id));
        const hidden = this.selectedIds.filter((id) => !visible.has(id));
        this.selectedIds = [...hidden, ...allowed.map((row) => row.id)];
    }

    selectAll() {
        const ids = new Set(this.selectedIds);
        this.visibleRows.filter((row) => !row.held && !row.applied).forEach((row) => ids.add(row.id));
        this.selectedIds = [...ids];
    }

    clearSelection() {
        this.selectedIds = [];
    }

    openReview() {
        this.warnAck = false;
        this.partsRowId = undefined;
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
            await saveChoices({ sessionId: this.session.id, itemIds: this.selectedIds, skippedJson: this.skippedJson() });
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
                const ok = view.status === "Done";
                this.toast(ok ? "Decomposition deploy finished" : "Decomposition deploy finished with errors", view.resultSummary, ok ? "success" : "error");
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
            const applied = APPLIED.includes(row.deployStatus);
            return {
                ...row,
                held,
                applied,
                searchText: [row.recordName, row.swimlane, row.differingFields, row.notes].join(" ").toLowerCase(),
                changeClass: this.changeClass(row.changeType),
                resultLabel: row.deployStatus === "Pending" ? "" : row.deployStatus,
                resultClass: row.deployStatus === "Error" ? "slds-text-color_error" : applied ? "slds-text-color_success" : ""
            };
        });
        this.selectedIds = this.rows.filter((row) => row.selected && !row.held && !row.applied).map((row) => row.id);
        await this.loadParts();
    }

    async loadParts() {
        const raw = (await listParts({ sessionId: this.session.id })) || {};
        const partsByRow = {};
        const offByRow = {};
        Object.keys(raw).forEach((rowId) => {
            try {
                const parts = JSON.parse(raw[rowId]) || [];
                partsByRow[rowId] = parts;
                offByRow[rowId] = parts.filter((part) => part.ticked === false && !part.locked).map((part) => part.id);
            } catch (e) {
                partsByRow[rowId] = [];
            }
        });
        this.partsByRow = partsByRow;
        this.offByRow = offByRow;
        this.partsRowId = undefined;
    }

    changeClass(change) {
        if (change === "HOLD") {
            return "slds-text-color_weak";
        }
        return change === "DELETE" ? "slds-text-color_error" : "slds-text-color_success";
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