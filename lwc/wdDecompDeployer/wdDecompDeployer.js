import { LightningElement, api, track } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import LightningConfirm from "lightning/confirm";
import startCheck from "@salesforce/apex/WD_DecompDeployerCtrl.startCheck";
import saveSelection from "@salesforce/apex/WD_DecompDeployerCtrl.saveSelection";
import startApply from "@salesforce/apex/WD_DecompDeployerCtrl.startApply";
import getSession from "@salesforce/apex/WD_WorkspaceDeployerCtrl.getSession";
import listDiffs from "@salesforce/apex/WD_WorkspaceDeployerCtrl.listDiffs";

const POLL_MS = 2500;
const RUNNING = ["Comparing", "Deploying"];
const APPLIED = ["Created", "Updated", "Deleted"];

const MODES = [
    { value: "create", label: "Create", icon: "utility:add", text: "Copy rules the target is missing, with their enrichment rules and condition." },
    { value: "modify", label: "Modify", icon: "utility:edit", text: "Align rules on both orgs whose fields, condition or enrichment rules differ." },
    { value: "delete", label: "Delete", icon: "utility:delete", text: "Remove rules and their enrichment rules from the target." }
];

const COLUMNS = [
    { label: "Source → Destination", fieldName: "swimlane", initialWidth: 220, wrapText: true },
    { label: "Rule", fieldName: "recordName", initialWidth: 220, wrapText: true },
    { label: "Change", fieldName: "changeType", initialWidth: 95, cellAttributes: { class: { fieldName: "changeClass" } } },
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
        return this.rows.filter((row) => (this.showHeld || !row.held) && (!needle || row.searchText.includes(needle)));
    }

    get selectedRows() {
        const wanted = new Set(this.selectedIds);
        return this.rows.filter((row) => wanted.has(row.id));
    }

    get reviewDisabled() {
        return this.busy || this.selectedIds.length === 0;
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