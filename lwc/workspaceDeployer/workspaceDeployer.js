import { LightningElement, track, wire } from "lwc";
import { ShowToastEvent } from "lightning/platformShowToastEvent";
import { CurrentPageReference, NavigationMixin } from "lightning/navigation";
import LightningConfirm from "lightning/confirm";
import getBootstrap from "@salesforce/apex/WD_WorkspaceDeployerCtrl.getBootstrap";
import authorizePassword from "@salesforce/apex/WD_WorkspaceDeployerCtrl.authorizePassword";
import authorizeSession from "@salesforce/apex/WD_WorkspaceDeployerCtrl.authorizeSession";
import oauthStartUrl from "@salesforce/apex/WD_WorkspaceDeployerCtrl.oauthStartUrl";
import pingConnection from "@salesforce/apex/WD_WorkspaceDeployerCtrl.pingConnection";
import listWorkspaces from "@salesforce/apex/WD_WorkspaceDeployerCtrl.listWorkspaces";
import startCompare from "@salesforce/apex/WD_WorkspaceDeployerCtrl.startCompare";
import getSession from "@salesforce/apex/WD_WorkspaceDeployerCtrl.getSession";
import listDiffs from "@salesforce/apex/WD_WorkspaceDeployerCtrl.listDiffs";
import setSelected from "@salesforce/apex/WD_WorkspaceDeployerCtrl.setSelected";
import previewDeploy from "@salesforce/apex/WD_WorkspaceDeployerCtrl.previewDeploy";
import startDeploy from "@salesforce/apex/WD_WorkspaceDeployerCtrl.startDeploy";
import startUnlink from "@salesforce/apex/WD_WorkspaceDeployerCtrl.startUnlink";

const RESUME_KEY = "workspaceDeployer.loginResume";
const RESUME_MAX_AGE_MS = 30 * 60 * 1000;

export default class WorkspaceDeployer extends NavigationMixin(LightningElement) {
    @track connections = [];
    @track workspaceOptions = [];
    @track diffs = [];
    @track session;
    @track preview;
    @track banner;
    hostOrgId;
    hostAlias = "Current Org";
    keyField = "Global_Key__c";
    sourceId;
    targetId;
    workspaceName;
    loading = false;
    pollId;
    showAuth = false;
    showConfirm = false;
    authAlias = "";
    authMethod = "session";
    oauthHandled = false;
    authUsername = "";
    authPassword = "";
    authToken = "";
    authInstanceUrl = "";
    authAccessToken = "";
    filterKind = "";
    filterChange = "";
    nameSort = "";
    stale = false;
    activeTab = "delta";
    showOrgHub = false;
    showAddOrg = false;
    showContextDeployer = false;
    showDecompDeployer = false;
    authFromHub = false;
    addOrgAlias = "";
    addOrgInstanceUrl = "";
    confirmMode = "deploy";
    bannerTimer;
    expandedIds = {};
    deltaSearch = "";
    mapSearch = "";
    mapChangesOnly = false;
    authFailedById = {};
    pendingAuthRole;

    get connectionOptions() {
        return (this.connections || [])
            .filter((row) => row.alias)
            .map((row) => ({
                label: `${row.alias} · ${this.statusLabelFor(row)}`,
                value: this.pickerValue(row)
            }));
    }

    get pendingOrgs() {
        return (this.connections || []).filter((row) => !row.isHost && !this.isConnectionActive(row) && this.isSelectedPicker(row));
    }

    get hasPendingOrgs() {
        return this.pendingOrgs.length > 0;
    }

    get pendingOrgNames() {
        return this.pendingOrgs.map((row) => row.alias).join(" and ");
    }

    get pendingVerb() {
        return this.pendingOrgs.length === 1 ? "needs" : "need";
    }

    pickerValue(row) {
        return row && row.id ? row.id : "new:" + ((row && row.alias) || "");
    }

    isSavedId(value) {
        return Boolean(value) && !String(value).startsWith("new:");
    }

    rowFor(value) {
        if (!value) {
            return null;
        }
        if (String(value).startsWith("new:")) {
            const alias = String(value).substring(4);
            return (this.connections || []).find((row) => row.alias === alias);
        }
        return (this.connections || []).find((row) => row.id === value);
    }

    isSelectedPicker(row) {
        const value = this.pickerValue(row);
        return value === this.sourceId || value === this.targetId;
    }

    statusLabelFor(row) {
        if (!row) {
            return "Needs token";
        }
        if (row.isHost || this.isConnectionActive(row)) {
            return "Active";
        }
        if (this.isExpired(row) || (row.id && this.authFailedById[row.id]) || row.status === "Expired") {
            return "Token expired";
        }
        return "Needs token";
    }

    get extraSelectedCount() {
        return (this.diffs || []).filter((row) => row.selected && row.changeType === "EXTRA").length;
    }

    get unlinkDisabled() {
        const status = this.session && this.session.status;
        const statusOk = status === "Ready" || status === "Done" || status === "Error";
        return this.busy || this.stale || !this.session || !statusOk || this.extraSelectedCount === 0;
    }

    get isUnlinkConfirm() {
        return this.confirmMode === "unlink";
    }

    get hasPreview() {
        return this.previewRows.length > 0;
    }

    get selectedTabLabel() {
        return "Selected (" + this.selectedCount + ")";
    }

    get deltaTabLabel() {
        return "Delta";
    }

    get resultsTabLabel() {
        return this.deployErrorCount ? "Results (" + this.deployErrorCount + " errors)" : "Results";
    }

    get resultRows() {
        return (this.diffs || []).filter((row) => row.deployStatus);
    }

    get hasResultRows() {
        return this.resultRows.length > 0;
    }

    get resultOkCount() {
        return this.resultRows.filter((row) => row.deployStatus && row.deployStatus !== "Error").length;
    }

    get orgCards() {
        return (this.connections || []).map((row) => {
            const active = this.isConnectionActive(row);
            const needsReauth = Boolean(row.needsReauth) || (!row.isHost && !active);
            let statusLabel = this.statusLabelFor(row);
            let detail = row.username || row.instanceUrl || "No saved session yet.";
            if (row.isHost || active) {
                statusLabel = "Active";
                detail = row.isHost
                    ? "Local DML on this sandbox."
                    : row.username || row.instanceUrl || "Remote REST session is valid.";
            } else if (this.isExpired(row) || (row.id && this.authFailedById[row.id])) {
                statusLabel = "Token expired";
                detail = "Session is not valid. Reauthorise org with a fresh Access Token, or log in.";
            } else {
                detail = "No saved session. Reauthorise org to connect this sandbox.";
            }
            return {
                alias: row.alias,
                id: row.id,
                statusLabel,
                chipClass: active ? "wd-chip wd-chip_ok" : "wd-chip wd-chip_warn",
                cardClass: active ? "wd-org-status wd-org-status_active" : "wd-org-status wd-org-status_idle",
                detail,
                showActive: active,
                needsReauth,
                actionLabel: "Reauthorise org"
            };
        });
    }

    isConnectionActive(row) {
        if (!row) {
            return false;
        }
        if (row.isHost) {
            return true;
        }
        if (row.needsReauth === true) {
            return false;
        }
        if (row.id && this.authFailedById[row.id]) {
            return false;
        }
        if (this.isExpired(row)) {
            return false;
        }
        if (row.tokenValid === true) {
            return true;
        }
        if (row.tokenValid === false) {
            return false;
        }
        return Boolean(row.id) && row.status === "Connected";
    }

    isExpired(row) {
        const err = ((row && row.lastError) || "").toLowerCase();
        const status = ((row && row.status) || "").toLowerCase();
        return (
            status === "expired" ||
            status === "error" ||
            err.includes("expired") ||
            err.includes("unauthorized") ||
            err.includes("invalid_session")
        );
    }

    get hasImplied() {
        return this.impliedRows.length > 0;
    }

    get hasSession() {
        return Boolean(this.session && this.session.id);
    }

    get hasFilteredDiffs() {
        return this.filteredDiffs.length > 0;
    }

    get kindOptions() {
        return [
            { label: "All kinds", value: "" },
            { label: "Workspace", value: "Workspace" },
            { label: "Swimlane", value: "Swimlane" },
            { label: "Step", value: "Step" },
            { label: "Execution Rule", value: "ExecutionRule" },
            { label: "Resume Rule", value: "ResumeRule" },
            { label: "Scenario", value: "Scenario" },
            { label: "Scenario Rule", value: "ScenarioRule" },
            { label: "Dependency", value: "Dependency" },
            { label: "Context", value: "Context" }
        ];
    }

    get changeOptions() {
        return [
            { label: "All changes", value: "" },
            { label: "CREATE (missing)", value: "CREATE" },
            { label: "UPDATE (delta)", value: "UPDATE" },
            { label: "EXTRA (target only)", value: "EXTRA" },
            { label: "ORDER (step order, info only)", value: "ORDER" },
            { label: "CONTEXT (tag not hydrated or catalog gap, info only)", value: "CONTEXT" }
        ];
    }

    get authMethodOptions() {
        return [
            { label: "Access token", value: "session" },
            { label: "Log in to this org", value: "oauth" },
            { label: "Username + password", value: "password" }
        ];
    }

    get isSessionAuth() {
        return this.authMethod === "session";
    }

    get isOAuthAuth() {
        return this.authMethod === "oauth";
    }

    get isPasswordAuth() {
        return this.authMethod === "password";
    }

    get authConnectLabel() {
        if (this.isPasswordAuth) {
            return "Connect";
        }
        if (this.isOAuthAuth) {
            return "Log in to this org";
        }
        return "Connect with access token";
    }

    get sourceStatus() {
        return this.detailFor(this.sourceId);
    }

    get targetStatus() {
        return this.detailFor(this.targetId);
    }

    get sourceChip() {
        return this.chipFor(this.sourceId);
    }

    get targetChip() {
        return this.chipFor(this.targetId);
    }

    get targetName() {
        const row = this.rowFor(this.targetId);
        return (row && row.alias) || "the target org";
    }

    get sourceChipClass() {
        return this.chipClass(this.sourceId);
    }

    get targetChipClass() {
        return this.chipClass(this.targetId);
    }

    get sameOrg() {
        return Boolean(this.sourceId && this.targetId && this.sourceId === this.targetId);
    }

    get runLocked() {
        const status = this.session && this.session.status;
        return status === "Comparing" || status === "Deploying";
    }

    get busy() {
        return this.loading || this.runLocked;
    }

    // The server counts this run only, including parent rows it adds; rows on the page also carry older deploys.
    get deployAppliedCount() {
        const s = this.session || {};
        return (s.createCount || 0) + (s.updateCount || 0) + (s.skipCount || 0) + (s.errorCount || 0);
    }

    get busyLabel() {
        const status = this.session && this.session.status;
        if (status === "Deploying") {
            const total = (this.session && this.session.selectedCount) || 0;
            const applied = Math.min(this.deployAppliedCount, total);
            if (total > 0) {
                return "Deploying in batches… " + applied + " of " + total + " rows applied";
            }
            return "Deploying selected rows in batches…";
        }
        if (status === "Comparing" || this.loading) {
            return "Reading both orgs and building the delta…";
        }
        return "Working…";
    }

    get compareDisabled() {
        return (
            this.busy ||
            !this.isSavedId(this.sourceId) ||
            !this.isSavedId(this.targetId) ||
            !this.workspaceName ||
            this.sameOrg
        );
    }

    get compareLabel() {
        return this.hasSession ? "Compare again" : "Compare";
    }

    get workspacePlaceholder() {
        if (!this.sourceId) {
            return "Pick a source org, then a workspace";
        }
        if (!this.workspaceOptions.length) {
            return "Workspaces load when you pick a source or Compare";
        }
        return "Select a Fulfillment Workspace";
    }

    get deployDisabled() {
        const status = this.session && this.session.status;
        const statusOk = status === "Ready" || status === "Done" || status === "Error";
        return this.busy || this.stale || !this.session || !statusOk || this.selectedCount === 0;
    }

    get deployErrorCount() {
        return (this.diffs || []).filter((row) => row.deployStatus === "Error").length;
    }

    get hasDeployErrors() {
        return this.deployErrorCount > 0;
    }

    get filteredDiffs() {
        const needle = (this.deltaSearch || "").trim().toLowerCase();
        const rows = (this.diffs || []).filter((row) => {
            const kindOk = !this.filterKind || row.kind === this.filterKind;
            const changeOk = !this.filterChange || row.changeType === this.filterChange;
            const textOk =
                !needle ||
                [row.recordName, row.swimlane, row.kind, row.globalKey, row.differingFields, row.notes]
                    .join(" ")
                    .toLowerCase()
                    .indexOf(needle) >= 0;
            return kindOk && changeOk && textOk;
        });
        if (this.nameSort) {
            const direction = this.nameSort === "asc" ? 1 : -1;
            rows.sort(
                (a, b) =>
                    direction *
                    (a.recordName || "").localeCompare(b.recordName || "", undefined, { numeric: true, sensitivity: "base" })
            );
        }
        return rows.map((row) => this.rowView(row));
    }

    rowView(row) {
        const expanded = Boolean(this.expandedIds[row.id]);
        const fields = this.splitFields(row.differingFields);
        return {
            ...row,
            expanded,
            groupClass: expanded ? "wd-rowgroup wd-rowgroup_open" : "wd-rowgroup",
            ariaExpanded: expanded ? "true" : "false",
            toggleTitle: expanded ? "Hide details" : "Show details",
            fieldChips: fields,
            fieldPreview: fields.slice(0, 3),
            fieldMore: fields.length > 3 ? "+" + (fields.length - 3) : "",
            hasFields: fields.length > 0,
            hasSourceRecord: Boolean(row.sourceId),
            hasTargetRecord: Boolean(row.targetId)
        };
    }

    splitFields(value) {
        return String(value || "")
            .split(/[,;]\s*/)
            .map((label) => label.trim())
            .filter((label) => label)
            .map((label, idx) => ({ key: idx + "|" + label, label }));
    }

    get sourceSideLabel() {
        return "Source · " + this.aliasFor(this.sourceId);
    }

    get targetSideLabel() {
        return "Target · " + this.aliasFor(this.targetId);
    }

    get toggleAllLabel() {
        const rows = this.filteredDiffs;
        return rows.length > 0 && rows.every((row) => row.expanded) ? "Collapse all" : "Expand all";
    }

    handleToggleRow(event) {
        const id = event.currentTarget.dataset.id;
        this.expandedIds = { ...this.expandedIds, [id]: !this.expandedIds[id] };
    }

    handleToggleAll() {
        const rows = this.filteredDiffs;
        const open = !rows.every((row) => row.expanded);
        const next = {};
        if (open) {
            rows.forEach((row) => {
                next[row.id] = true;
            });
        }
        this.expandedIds = next;
    }

    openRowRecord(event) {
        const { id, side } = event.currentTarget.dataset;
        const row = (this.diffs || []).find((item) => item.id === id);
        if (!row) {
            return;
        }
        const url =
            side === "target"
                ? this.recordUrl(this.targetInstanceUrl, row.objectApiName, row.targetId)
                : this.recordUrl(this.sourceInstanceUrl, row.objectApiName, row.sourceId);
        if (url) {
            window.open(url, "_blank");
        }
    }

    async handleCopyKey(event) {
        const key = event.currentTarget.dataset.key;
        if (!key) {
            return;
        }
        try {
            await navigator.clipboard.writeText(key);
            this.toast("Copied", key, "success");
        } catch (e) {
            this.toast("Copy not available", "Open the row details and select the key text instead.", "warning");
        }
    }

    get nameSortIcon() {
        return this.nameSort === "asc" ? "utility:arrowup" : "utility:arrowdown";
    }

    get nameSorted() {
        return !!this.nameSort;
    }

    get nameAriaSort() {
        if (!this.nameSort) {
            return "none";
        }
        return this.nameSort === "asc" ? "ascending" : "descending";
    }

    get nameSortTitle() {
        if (this.nameSort === "asc") {
            return "Sorted A to Z. Click to sort Z to A.";
        }
        if (this.nameSort === "desc") {
            return "Sorted Z to A. Click to show the Compare order again.";
        }
        return "Click to sort by Name, A to Z.";
    }

    handleNameSort() {
        const next = { "": "asc", asc: "desc", desc: "" };
        this.nameSort = next[this.nameSort];
    }

    get headerCheckTitle() {
        if (this.filterChange === "EXTRA") {
            return "Select every EXTRA row on this page, then Unlink extras.";
        }
        if (!this.filterKind && !this.filterChange) {
            return "Select every CREATE and UPDATE row except swimlane moves and dependency scope changes. Same as Select all deltas. EXTRA rows are ticked one by one for Unlink.";
        }
        return "Select only the CREATE and UPDATE rows in this Kind/Change filter, except swimlane moves and dependency scope changes. EXTRA still uses its own ticks for Unlink.";
    }

    get selectableVisible() {
        const rows = this.filteredDiffs;
        if (this.headerSelectsExtras) {
            return rows.filter((row) => row.changeType === "EXTRA");
        }
        return rows.filter((row) => this.isDeployable(row) && !this.isOptIn(row));
    }

    isDeployable(row) {
        return row.changeType === "CREATE" || row.changeType === "UPDATE";
    }

    isMove(row) {
        return (
            row.kind === "Step" &&
            row.changeType === "UPDATE" &&
            (row.differingFields || "").indexOf("StepDefinitionGroupId") >= 0
        );
    }

    isScopeChange(row) {
        return (
            row.kind === "Dependency" &&
            row.changeType === "UPDATE" &&
            (row.differingFields || "").indexOf("DependencyScope") >= 0
        );
    }

    isOptIn(row) {
        return this.isMove(row) || this.isScopeChange(row);
    }

    get headerSelectsExtras() {
        const rows = this.filteredDiffs;
        return this.filterChange === "EXTRA" || (rows.length > 0 && rows.every((row) => row.changeType === "EXTRA"));
    }

    get allVisibleSelected() {
        const rows = this.selectableVisible;
        return rows.length > 0 && rows.every((row) => row.selected);
    }

    get createCount() {
        return this.countType("CREATE");
    }

    get updateCount() {
        return this.countType("UPDATE");
    }

    get extraCount() {
        return this.countType("EXTRA");
    }

    get selectedCount() {
        return (this.diffs || []).filter((row) => row.selected && this.isDeployable(row)).length;
    }

    get emptyTitle() {
        if (this.stale) {
            return "Orgs changed";
        }
        if (this.session && this.session.status === "Error") {
            return "Compare did not finish";
        }
        if (this.diffs.length && !this.filteredDiffs.length) {
            return "Nothing matches these filters";
        }
        return "Orgs already match";
    }

    get emptyBody() {
        if (this.stale) {
            return "Source or target changed. Compare again to load a fresh delta.";
        }
        if (this.session && this.session.status === "Error") {
            return this.session.errorMessage || "See the banner above for why this run failed.";
        }
        if (this.diffs.length && !this.filteredDiffs.length) {
            return "Clear the search, Kind or Change filters to see every row.";
        }
        return "No CREATE, UPDATE, EXTRA, ORDER, or CONTEXT rows for this workspace.";
    }

    get orgHubTitle() {
        return this.showAddOrg ? "Add an org" : "Org status";
    }

    get authTitle() {
        const alias = (this.authAlias || "").trim();
        return alias ? "Authorize " + alias : "Add an org";
    }

    get orgHubHelp() {
        return this.showAddOrg
            ? "Enter an alias and the sandbox my-domain URL, then continue to paste an access token."
            : "Active means the saved token is still valid. Reauthorise org when it is expired or missing. Paste Access Token and Instance URL from sf org display, or Log in to this org. " +
              this.hostAlias +
              " is always this sandbox.";
    }

    get workspaceMissingOnTarget() {
        return Boolean(this.session && this.session.workspaceMissingOnTarget);
    }

    get sourceWorkspaceUrl() {
        return this.workspaceRecordUrl(this.sourceInstanceUrl, this.session && this.session.sourceWorkspaceId);
    }

    get targetWorkspaceUrl() {
        return this.workspaceRecordUrl(this.targetInstanceUrl, this.session && this.session.targetWorkspaceId);
    }

    get sourceInstanceUrl() {
        return (this.session && this.session.sourceInstanceUrl) || this.instanceFor(this.sourceId);
    }

    get targetInstanceUrl() {
        return (this.session && this.session.targetInstanceUrl) || this.instanceFor(this.targetId);
    }

    get sourceViewDisabled() {
        return !this.sourceWorkspaceUrl;
    }

    get targetViewDisabled() {
        return !this.targetWorkspaceUrl;
    }

    get confirmTitle() {
        if (this.isUnlinkConfirm) {
            return "Unlink extras from the target workspace";
        }
        return this.workspaceMissingOnTarget ? "Create workspace on target" : "Confirm deployment";
    }

    get confirmBody() {
        if (this.isUnlinkConfirm) {
            return (
                this.extraSelectedCount +
                " EXTRA component(s) will be unlinked from " +
                this.targetChip +
                ". Steps stay in the org on a leftover group (runtime FulfillmentStep can block delete). Scenarios, dependencies, and extra swimlanes are removed from this workspace."
            );
        }
        if (this.workspaceMissingOnTarget) {
            return (
                "This plan is missing on " +
                this.targetName +
                ". " +
                this.selectedCount +
                " component(s) will be created in source order (workspace, swimlanes, scenarios, steps). " +
                this.keyLabel +
                " reuse prevents duplicates."
            );
        }
        return (
            this.selectedCount +
            " change(s) will be created or patched on " +
            this.targetName +
            " using " +
            this.keyLabel +
            ". Unticked diffs stay as they are."
        );
    }

    get keyLabel() {
        return !this.keyField || this.keyField === "Global_Key__c" ? "Global Key" : this.keyField;
    }

    get mapLanes() {
        const needle = (this.mapSearch || "").trim().toLowerCase();
        const filtering = Boolean(needle) || this.mapChangesOnly;
        return this.allMapLanes
            .map((lane) => {
                const laneHit = Boolean(needle) && (lane.name || "").toLowerCase().indexOf(needle) >= 0;
                const nodes = lane.nodes.filter((node) => {
                    const changeOk = !this.mapChangesOnly || node.change !== "MATCH" || node.hasDetails;
                    const textOk = !needle || laneHit || ((node.name || "") + " " + (node.kind || "")).toLowerCase().indexOf(needle) >= 0;
                    return changeOk && textOk;
                });
                const changed = lane.nodes.filter((node) => node.change !== "MATCH" || node.hasDetails).length;
                return {
                    ...lane,
                    nodes,
                    countLabel: filtering ? nodes.length + " of " + lane.nodes.length : String(lane.nodes.length),
                    changedLabel: changed ? changed + " changed" : ""
                };
            })
            .filter((lane) => !filtering || lane.nodes.length > 0 || lane.change !== "MATCH");
    }

    get hasVisibleLanes() {
        return this.mapLanes.length > 0;
    }

    get mapSummary() {
        const lanes = this.allMapLanes;
        let nodes = 0;
        let changed = 0;
        lanes.forEach((lane) => {
            nodes += lane.nodes.length;
            changed += lane.nodes.filter((node) => node.change !== "MATCH" || node.hasDetails).length;
        });
        return lanes.length + " swimlanes · " + nodes + " steps and scenarios · " + changed + " with changes";
    }

    get allMapLanes() {
        const raw = this.session && this.session.workspaceMapJson;
        if (!raw) {
            return [];
        }
        let parsed;
        try {
            parsed = JSON.parse(raw);
        } catch (e) {
            return [];
        }
        return (parsed.lanes || []).map((lane) => {
            const change = (lane.change || "MATCH").toLowerCase();
            return {
                name: lane.name,
                change: lane.change || "MATCH",
                laneClass: "wd-draw-lane wd-draw-lane_" + change,
                changeClass: "wd-pill wd-pill_" + change,
                nodes: (lane.nodes || []).map((node) => {
                    const nodeChange = (node.change || "MATCH").toLowerCase();
                    return {
                        key: (lane.name || "") + "|" + (node.kind || "") + "|" + (node.name || "") + "|" + (node.change || ""),
                        kind: node.kind,
                        name: node.name,
                        change: node.change || "MATCH",
                        objectApi: node.objectApi,
                        sourceId: node.sourceId,
                        targetId: node.targetId,
                        hasDetails: (node.details || []).length > 0,
                        nodeClass: "wd-draw-node wd-draw-node_" + nodeChange,
                        kindClass: "wd-node-kind wd-node-kind_" + String(node.kind || "").toLowerCase().replace(/[^a-z]/g, ""),
                        changeClass: "wd-pill wd-pill_" + nodeChange,
                        details: (node.details || []).map((detail, idx) => ({
                            key: (node.name || "") + "|" + idx,
                            change: detail.change,
                            kind: detail.kind,
                            note: detail.note,
                            fields: detail.fields,
                            changeClass: "wd-pill wd-pill_" + (detail.change || "").toLowerCase()
                        }))
                    };
                })
            };
        });
    }

    get hasMapLanes() {
        return this.allMapLanes.length > 0;
    }

    get previewRows() {
        return ((this.preview && this.preview.moving) || []).map((row) => {
            const found = /Target has \d+ compiled rules, source has \d+: [^.]*\./.exec(row.notes || "");
            return { ...row, ruleWarning: found ? found[0] : null };
        });
    }

    get impliedRows() {
        return (this.preview && this.preview.impliedParents) || [];
    }

    get bannerClass() {
        const tone = this.banner && this.banner.tone ? this.banner.tone : "info";
        return `wd-alert wd-alert_${tone}`;
    }

    get currentStep() {
        if (this.session && (this.session.status === "Deploying" || this.session.status === "Done")) {
            return 4;
        }
        if (this.hasSession && this.selectedCount > 0 && !this.stale) {
            return 3;
        }
        if (this.hasSession && !this.stale) {
            return 2;
        }
        if (this.sourceId && this.targetId && !this.sameOrg) {
            return 2;
        }
        return 1;
    }

    get stepConnectClass() {
        return this.stepClass(1);
    }

    get stepCompareClass() {
        return this.stepClass(2);
    }

    get stepSelectClass() {
        return this.stepClass(3);
    }

    get stepDeployClass() {
        return this.stepClass(4);
    }

    async connectedCallback() {
        await this.refreshBootstrap();
        await this.resumeAfterLogin();
    }

    // Log in to this org leaves the page, so the picks ride along in this tab's sessionStorage.
    saveResume(alias) {
        try {
            window.sessionStorage.setItem(
                RESUME_KEY,
                JSON.stringify({
                    alias,
                    role: this.pendingAuthRole || null,
                    sourceId: this.sourceId || null,
                    targetId: this.targetId || null,
                    workspaceName: this.workspaceName || null,
                    sessionId: this.session && this.session.id ? this.session.id : null,
                    stale: this.stale,
                    activeTab: this.activeTab,
                    filterKind: this.filterKind,
                    filterChange: this.filterChange,
                    savedAt: Date.now()
                })
            );
        } catch (e) {
            // Storage blocked: the login still works, the page just starts fresh.
        }
    }

    takeResume() {
        try {
            const raw = window.sessionStorage.getItem(RESUME_KEY);
            window.sessionStorage.removeItem(RESUME_KEY);
            const saved = raw ? JSON.parse(raw) : null;
            return saved && Date.now() - saved.savedAt < RESUME_MAX_AGE_MS ? saved : null;
        } catch (e) {
            return null;
        }
    }

    savedConnectionId(value) {
        if (!value || !String(value).startsWith("new:")) {
            return value && this.rowFor(value) ? value : null;
        }
        const row = this.rowFor(value);
        return row && row.id ? row.id : value;
    }

    async resumeAfterLogin() {
        const saved = this.takeResume();
        if (!saved) {
            return;
        }
        this.sourceId = this.savedConnectionId(saved.sourceId) || this.sourceId;
        this.targetId = this.savedConnectionId(saved.targetId) || this.targetId;
        const connected = (this.connections || []).find((row) => row.alias === saved.alias && row.id);
        if (connected && saved.role === "source") {
            this.sourceId = connected.id;
        } else if (connected && saved.role === "target") {
            this.targetId = connected.id;
        }
        this.filterKind = saved.filterKind || "";
        this.filterChange = saved.filterChange || "";
        this.loading = true;
        try {
            if (this.isSavedId(this.sourceId)) {
                await this.loadWorkspaces(true);
            }
            if (saved.workspaceName) {
                this.workspaceName = saved.workspaceName;
            }
            if (saved.sessionId) {
                this.session = await getSession({ sessionId: saved.sessionId });
                this.stale = saved.stale === true;
                this.diffs = this.decorate(await listDiffs({ sessionId: saved.sessionId }));
                this.activeTab = saved.activeTab || "delta";
                if (!["Ready", "Done", "Error"].includes(this.session.status)) {
                    this.startPoll();
                    return;
                }
            }
        } catch (e) {
            this.session = null;
            this.diffs = [];
        }
        this.loading = false;
    }

    @wire(CurrentPageReference)
    gotPageRef(ref) {
        if (!ref || this.oauthHandled) {
            return;
        }
        const st = ref.state || {};
        const flag = st.c__oauth || st.oauth;
        if (!flag) {
            return;
        }
        this.oauthHandled = true;
        if (flag === "ok") {
            this.authFailedById = {};
            this.setBanner("success", "Org connected", "Salesforce login stored a fresh session. Your org, workspace and compare picks were kept.");
            this.refreshBootstrap();
        } else if (flag === "cancel") {
            this.setBanner("warning", "Login cancelled", "The org was not authorized.");
        } else if (flag === "err") {
            this.setBanner("error", "Salesforce login failed", st.c__msg || st.msg || "Open Authorize org and click Log in to this org again.");
        }
        this.dropLoginState(ref);
    }

    // The OAuth callback result lives in the URL; drop it so a refresh does not show it again.
    dropLoginState(ref) {
        const state = { ...(ref.state || {}) };
        ["c__oauth", "oauth", "c__msg", "msg"].forEach((key) => delete state[key]);
        this[NavigationMixin.Navigate]({ ...ref, state }, true);
    }

    disconnectedCallback() {
        this.stopPoll();
        this.clearBanner();
    }

    stepClass(step) {
        const current = this.currentStep;
        if (current === step) {
            return "wd-step wd-step_on";
        }
        return current > step ? "wd-step wd-step_done" : "wd-step";
    }

    countType(changeType) {
        return (this.diffs || []).filter((row) => row.changeType === changeType).length;
    }

    decorate(rows) {
        return (rows || []).map((row) => {
            const extra = row.changeType === "EXTRA";
            const order = row.changeType === "ORDER";
            const context = row.changeType === "CONTEXT";
            const appliedOk =
                row.deployStatus === "Created" ||
                row.deployStatus === "Updated" ||
                row.deployStatus === "Skipped";
            const selected = appliedOk ? false : Boolean(row.selected);
            const tone = (row.changeType || "").toLowerCase();
            return {
                ...row,
                isExtra: extra,
                selected,
                checkDisabled: this.stale || order || context,
                selectTitle: order
                    ? "Information only. Deploy cannot reorder steps; see Notes for the steps to recreate."
                    : context
                      ? (row.notes || "").indexOf("Catalog: ") === 0
                        ? "Information only. The product or classification is not on the target, so deploy has nothing to point at; Notes says what to fix."
                        : "Information only. Deploy does not change context mappings; Notes names the tag and mapping to fix on the target."
                      : extra
                      ? "Tick this EXTRA row, then Unlink extras to take it off the target workspace."
                      : this.isMove(row)
                        ? "Moves this step into the source swimlane, which changes which orders get it. Select all deltas skips it; tick it yourself."
                        : this.isScopeChange(row)
                          ? "Changes this dependency's scope in place, which changes how long the step waits. Select all deltas skips it; tick it yourself."
                          : "Include this row in the next deploy",
                changeClass: `wd-pill wd-pill_${tone}`,
                rowClass:
                    "wd-row" +
                    (selected ? " wd-row_selected" : "") +
                    (extra ? " wd-row_extra" : "") +
                    (row.deployStatus === "Error" ? " wd-row_error" : ""),
                deployClass:
                    row.deployStatus === "Error"
                        ? "wd-deploy wd-deploy_error"
                        : row.deployStatus
                          ? "wd-deploy"
                          : "wd-muted",
                deployLabel: row.deployStatus
                    ? row.deployMessage
                        ? row.deployStatus + ": " + row.deployMessage
                        : row.deployStatus
                    : "",
                lastModifiedAt: row.lastModifiedAt || "",
                targetLastModifiedAt: row.targetLastModifiedAt || "",
                mapClass: "wd-map-item wd-map-item_" + tone
            };
        });
    }

    chipFor(connectionId) {
        const row = this.rowFor(connectionId);
        if (!row) {
            return "Pick an org";
        }
        return this.statusLabelFor(row);
    }

    chipClass(connectionId) {
        const row = this.rowFor(connectionId);
        return this.isConnectionActive(row) ? "wd-chip wd-chip_ok" : "wd-chip wd-chip_warn";
    }

    detailFor(connectionId) {
        const row = this.rowFor(connectionId);
        if (!row) {
            return "Pick source and target. Authorize only if that org needs a token.";
        }
        if (row.isHost) {
            return "Writes use local DML on this sandbox.";
        }
        if (!this.isConnectionActive(row)) {
            return "This org needs a token. A Reauthorise window opens when you select it.";
        }
        return row.username ? row.username : "Remote REST using the saved session.";
    }

    aliasFor(connectionId) {
        const row = this.rowFor(connectionId);
        return row ? row.alias : "an org";
    }

    async refreshBootstrap() {
        this.loading = true;
        try {
            const boot = await getBootstrap();
            this.connections = boot.connections || [];
            this.hostOrgId = boot.hostOrgId;
            this.hostAlias = boot.hostAlias || "Current Org";
            this.keyField = boot.keyField || "Global_Key__c";
            this.ensureDefaultOrgs();
        } catch (e) {
            this.fail("Could not load org connections", e);
        } finally {
            this.loading = false;
        }
    }

    ensureDefaultOrgs() {
        const host = this.connections.find((row) => row.isHost && row.id);
        if (!this.targetId && host) {
            this.targetId = host.id;
        }
    }

    resetRun() {
        this.stopPoll();
        this.session = null;
        this.diffs = [];
        this.preview = null;
        this.showConfirm = false;
        this.stale = false;
        this.loading = false;
    }

    markStale(reason) {
        if (!this.hasSession) {
            this.resetRun();
            return;
        }
        this.stopPoll();
        this.stale = true;
        this.showConfirm = false;
        this.diffs = this.decorate(this.diffs);
        this.setBanner(
            "warning",
            "Results are out of date",
            reason + " Click Compare again to rebuild the delta for the new pair."
        );
    }

    async handleSource(event) {
        const previousWorkspace = this.workspaceName;
        this.sourceId = event.detail.value;
        this.workspaceName = "";
        this.workspaceOptions = [];
        this.markStale("Source org changed.");
        if (!(await this.ensureAuthorized("source"))) {
            return;
        }
        await this.loadWorkspaces(false);
        const stillThere = this.workspaceOptions.some((opt) => opt.value === previousWorkspace);
        if (stillThere) {
            this.workspaceName = previousWorkspace;
            await this.handleCompare();
        } else if (previousWorkspace) {
            this.setBanner(
                "info",
                "Source org changed",
                `"${previousWorkspace}" is not on ${this.aliasFor(this.sourceId)}. Pick a workspace, then Compare.`
            );
        }
    }

    async handleTarget(event) {
        this.targetId = event.detail.value;
        this.markStale("Target org changed.");
        if (!(await this.ensureAuthorized("target"))) {
            return;
        }
        if (this.workspaceName && this.isSavedId(this.sourceId) && !this.sameOrg) {
            await this.handleCompare();
        }
    }

    async handleWorkspace(event) {
        this.workspaceName = event.detail.value;
        this.markStale("Workspace changed.");
        this.setBanner(
            "info",
            this.workspaceName + " selected",
            "Click Compare to load the delta. The dropdown stays usable until Compare starts."
        );
    }

    async swapOrgs() {
        if (!this.sourceId && !this.targetId) {
            return;
        }
        const source = this.sourceId;
        this.sourceId = this.targetId;
        this.targetId = source;
        const previousWorkspace = this.workspaceName;
        this.workspaceName = "";
        this.workspaceOptions = [];
        this.markStale("Source and target were swapped.");
        if (!(await this.ensureAuthorized("source")) || !(await this.ensureAuthorized("target"))) {
            return;
        }
        await this.loadWorkspaces(false);
        if (previousWorkspace && this.workspaceOptions.some((opt) => opt.value === previousWorkspace)) {
            this.workspaceName = previousWorkspace;
            await this.handleCompare();
        }
    }

    handleKindFilter(event) {
        this.filterKind = event.detail.value;
    }

    handleChangeFilter(event) {
        this.filterChange = event.detail.value;
    }

    // KPI cards double as one-click Change filters. Clicking the active card clears the filter.
    handleKpiFilter(event) {
        const value = event.currentTarget.dataset.value;
        this.filterChange = this.filterChange === value ? "" : value;
    }

    kpiClass(value, tone) {
        return "wd-kpi wd-kpi_" + tone + (this.filterChange === value ? " wd-kpi_active" : "");
    }

    get kpiCreateClass() {
        return this.kpiClass("CREATE", "create");
    }

    get kpiUpdateClass() {
        return this.kpiClass("UPDATE", "update");
    }

    get kpiExtraClass() {
        return this.kpiClass("EXTRA", "extra");
    }

    get kpiSelectedClass() {
        return "wd-kpi wd-kpi_selected";
    }

    get showFloatBar() {
        return this.hasSession && this.activeTab === "delta" && this.selectedCount > 0;
    }

    get floatBarClass() {
        return this.showFloatBar ? "wd-float wd-float_on" : "wd-float";
    }

    get floatBarHidden() {
        return this.showFloatBar ? "false" : "true";
    }

    get ruleCheckWarning() {
        const summary = (this.session && this.session.resultSummary) || "";
        const marker = "Not checked: ";
        const at = summary.indexOf(marker);
        if (at < 0) {
            return "";
        }
        // The compare summary ends with ". <timings>"; a later deploy appends " · <result>".
        const text = summary.substring(at + marker.length).split(" · ")[0];
        const end = text.lastIndexOf(". ");
        return (end > 0 ? text.substring(0, end) : text).trim();
    }

    get floatBarText() {
        return this.selectedCount === 1 ? "row ticked to deploy" : "rows ticked to deploy";
    }

    handleHeaderChange(event) {
        if (this.busy) {
            return;
        }
        const ids = this.selectableVisible.map((row) => row.id);
        if (!ids.length) {
            return;
        }
        const selected = event.target.checked;
        const wanted = new Set(ids);
        this.diffs = this.decorate(
            this.diffs.map((row) => (wanted.has(row.id) ? { ...row, selected } : row))
        );
        this.pushSelection(ids, selected).catch((e) => {
            this.fail("Could not update visible ticks", e);
        });
    }

    async handleCheck(event) {
        const id = event.currentTarget.dataset.id;
        const selected = event.currentTarget.checked;
        const row = this.diffs.find((item) => item.id === id);
        if (!row) {
            return;
        }
        this.diffs = this.decorate(this.diffs.map((item) => (item.id === id ? { ...item, selected } : item)));
        try {
            await this.pushSelection([id], selected);
        } catch (e) {
            this.fail("Could not save that tick", e);
        }
    }

    async ensureAuthorized(role) {
        const value = role === "target" ? this.targetId : this.sourceId;
        const row = this.rowFor(value);
        if (!row || row.isHost) {
            return true;
        }
        if (!row.id) {
            this.promptAuthorize(row.alias, role);
            return false;
        }
        this.loading = true;
        try {
            const view = await pingConnection({ connectionId: row.id });
            this.mergeConnection(view);
            if (this.isConnectionActive(this.rowFor(view.id || value))) {
                this.clearAuthFailure(row.id);
                return true;
            }
            this.promptAuthorize(view.alias || row.alias, role);
            return false;
        } catch (e) {
            this.noteAuthFailure(row.id, this.err(e));
            this.promptAuthorize(row.alias, role);
            return false;
        } finally {
            this.loading = false;
        }
    }

    promptAuthorize(alias, role) {
        this.pendingAuthRole = role || null;
        this.authAlias = alias || "";
        this.applyInstanceForAlias(this.authAlias);
        this.authAccessToken = "";
        this.authMethod = "session";
        this.showAddOrg = false;
        this.showOrgHub = false;
        this.authFromHub = !role;
        this.showAuth = true;
    }

    mergeConnection(view) {
        if (!view || !view.alias) {
            return;
        }
        let found = false;
        this.connections = (this.connections || []).map((row) => {
            if (row.alias !== view.alias) {
                return row;
            }
            found = true;
            return { ...row, ...view };
        });
        if (!found) {
            this.connections = [...this.connections, view];
        }
    }

    async refreshOrgFlags() {
        const remotes = (this.connections || []).filter((row) => row.id && !row.isHost);
        for (const row of remotes) {
            try {
                const view = await pingConnection({ connectionId: row.id });
                this.mergeConnection(view);
            } catch (e) {
                this.noteAuthFailure(row.id, this.err(e));
            }
        }
    }

    async openOrgHub() {
        this.showAuth = false;
        this.showAddOrg = false;
        this.authFromHub = false;
        this.showOrgHub = true;
        await this.refreshOrgFlags();
    }

    openAddOrg() {
        this.showOrgHub = false;
        this.showAddOrg = false;
        this.authFromHub = false;
        this.authAlias = "";
        this.authInstanceUrl = "";
        this.authAccessToken = "";
        this.authMethod = "session";
        this.showAuth = true;
    }

    closeOrgHub() {
        this.dismissModals();
    }

    openContextDeployer() {
        if (this.orgPairReady("Deploy Context Attributes")) {
            this.showContextDeployer = true;
        }
    }

    closeContextDeployer() {
        this.showContextDeployer = false;
    }

    openDecompDeployer() {
        if (this.orgPairReady("Deploy Product Decomposition Rules")) {
            this.showDecompDeployer = true;
        }
    }

    closeDecompDeployer() {
        this.showDecompDeployer = false;
    }

    orgPairReady(action) {
        if (!this.isSavedId(this.sourceId) || !this.isSavedId(this.targetId)) {
            this.setBanner("error", "Select a source and target org first", `Pick both orgs under Organizations, then open ${action}.`);
            this.toast("Select a source and target org first", "Pick both orgs under Organizations.", "error");
            return false;
        }
        if (this.sameOrg) {
            this.setBanner("error", "Pick two different orgs", "Source and target are the same connection.");
            return false;
        }
        return true;
    }

    get contextSourceAlias() {
        return this.aliasFor(this.sourceId);
    }

    get contextTargetAlias() {
        return this.aliasFor(this.targetId);
    }

    dismissModals() {
        this.showAuth = false;
        this.showOrgHub = false;
        this.showAddOrg = false;
        this.authFromHub = false;
    }

    backToOrgHub() {
        this.showAuth = false;
        this.authFromHub = false;
        this.showOrgHub = true;
    }

    handleAddOrgField(event) {
        this[event.target.name] = event.detail.value;
    }

    continueAddOrg() {
        const alias = (this.addOrgAlias || "").trim();
        const instanceUrl = (this.addOrgInstanceUrl || "").trim();
        if (!alias) {
            this.setBanner(
                "warning",
                "Alias is required",
                "Enter the Salesforce CLI alias for this org."
            );
            return;
        }
        this.authAlias = alias;
        this.authInstanceUrl = instanceUrl || this.instanceFallback(alias);
        this.authAccessToken = "";
        this.showOrgHub = false;
        this.showAddOrg = false;
        this.authFromHub = true;
        this.authMethod = "session";
        this.showAuth = true;
    }

    startAuthorize(event) {
        const alias = event.currentTarget.dataset.alias || "";
        this.promptAuthorize(alias, null);
    }

    openAuth() {
        this.openOrgHub();
    }

    applyInstanceForAlias(alias) {
        const known = this.connections.find((row) => row.alias === alias);
        this.authInstanceUrl = known && known.instanceUrl ? known.instanceUrl : this.instanceFallback(alias);
    }

    instanceFallback(alias) {
        const known = (this.connections || []).find((row) => row.alias === alias);
        return known && known.instanceUrl ? known.instanceUrl : "";
    }

    handleAuthAlias(event) {
        this.authAlias = event.detail.value;
        this.applyInstanceForAlias(this.authAlias);
    }

    handleAuthAliasInput(event) {
        this.authAlias = event.detail.value;
    }

    closeAuth() {
        this.dismissModals();
    }

    handleAuthMethod(event) {
        this.authMethod = event.detail.value;
    }

    handleAuthMethodTile(event) {
        this.authMethod = event.currentTarget.dataset.value;
    }

    get authMethodTiles() {
        const tiles = [
            { value: "session", label: "Access token", text: "Paste the Instance URL and token from the sf CLI.", icon: "utility:key" },
            { value: "oauth", label: "Log in to this org", text: "Opens the Salesforce login page for that org.", icon: "utility:login" },
            { value: "password", label: "Username + password", text: "Username, password and security token.", icon: "utility:user" }
        ];
        return tiles.map((tile) => ({
            ...tile,
            selected: tile.value === this.authMethod ? "true" : "false",
            className: "wd-method" + (tile.value === this.authMethod ? " wd-method_on" : "")
        }));
    }

    handleDeltaSearch(event) {
        this.deltaSearch = event.detail.value || "";
    }

    handleMapSearch(event) {
        this.mapSearch = event.detail.value || "";
    }

    handleMapChangesOnly(event) {
        this.mapChangesOnly = event.target.checked;
    }

    handleAuthField(event) {
        const field = event.target.name;
        this[field] = event.detail.value;
    }

    async saveAuth() {
        if (this.isOAuthAuth) {
            await this.startOAuthLogin();
            return;
        }
        this.loading = true;
        try {
            const alias = (this.authAlias || "").trim();
            if (this.authMethod === "session" && !(this.authAccessToken || "").trim()) {
                throw new Error("Paste the Access Token from sf org display.");
            }
            if (!alias) {
                throw new Error("Alias is required.");
            }
            if (this.authMethod === "password") {
                await authorizePassword({
                    alias,
                    username: this.authUsername,
                    password: this.authPassword,
                    securityToken: this.authToken
                });
            } else {
                await authorizeSession({
                    alias,
                    instanceUrl: (this.authInstanceUrl || this.instanceFallback(alias)).trim(),
                    accessToken: this.authAccessToken
                });
            }
            this.dismissModals();
            this.authFailedById = {};
            this.setBanner("success", alias + " is connected", "Source and target now use this session.");
            this.toast("Authorized", alias + " is connected.", "success");
            await this.refreshBootstrap();
            const connected = this.connections.find((row) => row.alias === alias && row.id);
            if (connected && this.pendingAuthRole === "target") {
                this.targetId = connected.id;
            } else if (connected && this.pendingAuthRole === "source") {
                this.sourceId = connected.id;
            }
            this.pendingAuthRole = null;
            if (this.isSavedId(this.sourceId)) {
                await this.loadWorkspaces(false);
            }
        } catch (e) {
            this.fail("Authorize failed", e);
        } finally {
            this.loading = false;
        }
    }

    async startOAuthLogin() {
        const alias = (this.authAlias || "").trim();
        if (!alias) {
            this.fail("Alias is required", new Error("Enter an org alias."));
            return;
        }
        this.loading = true;
        try {
            const url = await oauthStartUrl({ alias });
            this.saveResume(alias);
            window.location.assign(url);
        } catch (e) {
            this.loading = false;
            this.fail("Could not start Salesforce login", e);
        }
    }

    async loadWorkspaces(silent) {
        const hush = silent === true;
        if (!this.isSavedId(this.sourceId)) {
            return;
        }
        try {
            const names = await listWorkspaces({ connectionId: this.sourceId });
            this.clearAuthFailure(this.sourceId);
            this.workspaceOptions = (names || []).map((name) => ({ label: name, value: name }));
            if (!this.workspaceOptions.length && !hush) {
                this.setBanner(
                    "warning",
                    "No workspaces on " + this.aliasFor(this.sourceId),
                    "The source org returned zero Fulfillment Workspace names. Confirm the session is for the right sandbox."
                );
            }
        } catch (e) {
            this.workspaceOptions = [];
            this.noteAuthFailure(this.sourceId, this.err(e));
            if (this.isAuthError(e)) {
                this.promptAuthorize(this.aliasFor(this.sourceId), "source");
                return;
            }
            if (!hush) {
                this.fail("Could not list workspaces on " + this.aliasFor(this.sourceId), e);
            }
        }
    }

    async handleCompare() {
        if (this.sameOrg) {
            this.setBanner("warning", "Pick two different orgs", "Source and target must not be the same connection.");
            return;
        }
        if (!this.isSavedId(this.sourceId) || !this.isSavedId(this.targetId) || !this.workspaceName) {
            this.setBanner(
                "warning",
                "Compare needs three things",
                "Choose a connected source, a connected target, and a workspace name."
            );
            return;
        }
        if (!(await this.ensureAuthorized("source")) || !(await this.ensureAuthorized("target"))) {
            return;
        }
        this.loading = true;
        this.stale = false;
        this.diffs = [];
        this.preview = null;
        this.activeTab = "delta";
        this.setBanner(
            "info",
            "Comparing " + this.workspaceName,
            this.aliasFor(this.sourceId) + " → " + this.aliasFor(this.targetId) + ". This reads both orgs; wait for the table to fill."
        );
        try {
            this.session = await startCompare({
                sourceConnectionId: this.sourceId,
                targetConnectionId: this.targetId,
                workspaceName: this.workspaceName
            });
            this.startPoll();
        } catch (e) {
            this.loading = false;
            if (this.isAuthError(e)) {
                this.noteAuthFailure(this.sourceId, this.err(e));
                this.noteAuthFailure(this.targetId, this.err(e));
                const source = this.rowFor(this.sourceId);
                if (source && !source.isHost && !this.isConnectionActive(source)) {
                    this.promptAuthorize(source.alias, "source");
                    return;
                }
                const target = this.rowFor(this.targetId);
                if (target && !target.isHost) {
                    this.promptAuthorize(target.alias, "target");
                    return;
                }
            }
            this.fail("Compare could not start", e);
        }
    }

    startPoll() {
        this.stopPoll();
        this.pollId = window.setInterval(() => {
            this.pollSession();
        }, 2000);
    }

    stopPoll() {
        if (this.pollId) {
            window.clearInterval(this.pollId);
            this.pollId = null;
        }
    }

    async pollSession() {
        if (!this.session || !this.session.id) {
            return;
        }
        try {
            this.session = await getSession({ sessionId: this.session.id });
            const status = this.session.status;
            if (status === "Deploying") {
                this.diffs = this.decorate(await listDiffs({ sessionId: this.session.id }));
                this.setBanner(
                    "info",
                    "Deploying in batches",
                    (this.session.resultSummary || "Applying CREATE and UPDATE rows.") +
                        " Salesforce runs one batch at a time so parent rows exist before children."
                );
                return;
            }
            if (status === "Ready" || status === "Done" || status === "Error") {
                this.stopPoll();
                this.loading = false;
                this.diffs = this.decorate(await listDiffs({ sessionId: this.session.id }));
                const rowErrors = this.diffs.filter((row) => row.deployStatus === "Error");
                const deployFailed =
                    status === "Error" &&
                    (this.session.errorCount > 0 ||
                        rowErrors.length > 0 ||
                        (this.session.resultSummary || "").indexOf("ERROR") >= 0);
                if (deployFailed || rowErrors.length) {
                    const first = rowErrors[0];
                    const detail =
                        this.session.errorMessage ||
                        (first && first.deployMessage) ||
                        this.session.resultSummary ||
                        "One or more rows failed.";
                    const title =
                        rowErrors.length > 1
                            ? "Deploy failed (" + rowErrors.length + " errors)"
                            : "Deploy failed";
                    this.activeTab = "results";
                    this.setBanner("error", title, this.friendly(detail));
                    this.toast(title, this.friendly(detail), "error");
                } else if (status === "Error") {
                    const title = this.diffs.length ? "Deploy failed" : "Compare failed";
                    if (this.diffs.length) {
                        this.activeTab = "results";
                    }
                    this.setBanner("error", title, this.friendly(this.session.errorMessage));
                    this.toast(title, this.friendly(this.session.errorMessage), "error");
                } else if (status === "Done") {
                    const summary = this.session.resultSummary || "Selected rows were applied on the target.";
                    this.activeTab = "results";
                    const title = (summary || "").indexOf("UNLINK") >= 0 ? "Extras unlinked" : "Deployment done";
                    this.setBanner("success", title, summary);
                    this.toast(title, summary, "success");
                } else {
                    this.activeTab = "delta";
                    if (this.workspaceMissingOnTarget) {
                        await this.prepareNewWorkspace();
                    } else {
                        this.setBanner(
                            "success",
                            this.workspaceName + " compared",
                            (this.session.resultSummary || "Delta is ready.") +
                                " Tick the rows to copy, then Review selected."
                        );
                    }
                }
            }
        } catch (e) {
            this.stopPoll();
            this.loading = false;
            this.fail("Lost the compare status", e);
        }
    }

    async handleSelectAll() {
        try {
            this.session = await setSelected({
                sessionId: this.session.id,
                itemIds: [],
                selected: true,
                selectAll: true
            });
            this.diffs = this.decorate(await listDiffs({ sessionId: this.session.id }));
        } catch (e) {
            this.fail("Could not select all deltas", e);
        }
    }

    async handleClear() {
        try {
            this.session = await setSelected({
                sessionId: this.session.id,
                itemIds: [],
                selected: false,
                selectAll: true
            });
            this.diffs = this.decorate(await listDiffs({ sessionId: this.session.id }));
        } catch (e) {
            this.fail("Could not clear ticks", e);
        }
    }

    async pushSelection(itemIds, selected) {
        this.session = await setSelected({
            sessionId: this.session.id,
            itemIds,
            selected,
            selectAll: false
        });
        this.diffs = this.decorate(await listDiffs({ sessionId: this.session.id }));
    }

    handleTab(event) {
        this.activeTab = event.target.value;
    }

    async prepareNewWorkspace() {
        await this.handleSelectAll();
        await this.openSelectedTab();
        this.setBanner(
            "info",
            "Workspace is new on " + this.aliasFor(this.targetId),
            "Every source component is listed below. Confirm to create the workspace first, then the rest of the graph. Existing " +
                this.keyLabel +
                " values are reused — nothing is duplicated."
        );
    }

    openSourceWorkspace() {
        this.openUrl(this.sourceWorkspaceUrl);
    }

    openTargetWorkspace() {
        this.openUrl(this.targetWorkspaceUrl);
    }

    openDrawRecord(event) {
        const objectApi = event.currentTarget.dataset.object;
        const targetId = event.currentTarget.dataset.target;
        const sourceId = event.currentTarget.dataset.source;
        const targetUrl = this.recordUrl(this.targetInstanceUrl, objectApi, targetId);
        const sourceUrl = this.recordUrl(this.sourceInstanceUrl, objectApi, sourceId);
        this.openUrl(targetUrl || sourceUrl);
    }

    openUrl(url) {
        if (!url) {
            this.setBanner(
                "warning",
                "Workspace is not on that org yet",
                "Compare first. View in target stays disabled until the workspace exists on the target."
            );
            return;
        }
        window.open(url, "_blank");
    }

    workspaceRecordUrl(instanceUrl, recordId) {
        return this.recordUrl(instanceUrl, "FulfillmentWorkspace", recordId);
    }

    recordUrl(instanceUrl, objectApi, recordId) {
        const host = this.toLightningHost(instanceUrl);
        if (!host || !objectApi || !recordId) {
            return null;
        }
        return host + "/lightning/r/" + objectApi + "/" + recordId + "/view";
    }

    toLightningHost(instanceUrl) {
        if (!instanceUrl) {
            return "";
        }
        return instanceUrl
            .replace(/\/$/, "")
            .replace(".my.salesforce.com", ".lightning.force.com")
            .replace(".cloudforce.com", ".lightning.force.com");
    }

    instanceFor(connectionId) {
        const row = this.rowFor(connectionId);
        return row && row.instanceUrl;
    }

    async openSelectedTab() {
        this.confirmMode = "deploy";
        if (this.stale) {
            this.setBanner("warning", "Compare is stale", "Org or workspace changed. Compare again before deploying.");
            return;
        }
        try {
            this.preview = await previewDeploy({ sessionId: this.session.id });
            if (!this.preview.moving || this.preview.moving.length === 0) {
                this.setBanner(
                    "warning",
                    "Nothing is ticked",
                    "Use the checkboxes in the first column, or Select all deltas. EXTRA rows use Unlink extras."
                );
                this.toast("Nothing selected", "Tick CREATE or UPDATE rows first.", "warning");
                return;
            }
            this.preview.moving = this.decorate(this.preview.moving);
            this.preview.impliedParents = this.decorate(this.preview.impliedParents || []);
            this.activeTab = "selected";
        } catch (e) {
            this.fail("Could not build the deploy preview", e);
        }
    }

    openUnlinkTab() {
        this.confirmMode = "unlink";
        const extras = (this.diffs || []).filter((row) => row.selected && row.changeType === "EXTRA");
        if (!extras.length) {
            this.setBanner("warning", "No extras ticked", "Tick EXTRA rows, then Unlink extras.");
            return;
        }
        this.preview = {
            moving: this.decorate(extras),
            impliedParents: []
        };
        this.activeTab = "selected";
    }

    backToDelta() {
        this.activeTab = "delta";
    }

    async openConfirm() {
        await this.openSelectedTab();
    }

    closeConfirm() {
        this.showConfirm = false;
    }

    get targetIsProduction() {
        const row = this.rowFor(this.targetId);
        return Boolean(row && row.isSandbox === false && !row.isHost);
    }

    async productionConfirmed(action) {
        if (!this.targetIsProduction) {
            return true;
        }
        return LightningConfirm.open({
            label: "Deploying to production",
            message:
                "You are about to " + action + " on " + this.aliasFor(this.targetId) +
                ", which is a production org. Confirm to continue.",
            theme: "warning"
        });
    }

    async confirmUnlink() {
        if (!(await this.productionConfirmed("unlink the ticked EXTRA rows"))) {
            return;
        }
        this.loading = true;
        this.activeTab = "results";
        this.setBanner("info", "Unlinking extras", "Taking ticked EXTRA rows off the target workspace.");
        try {
            this.session = await startUnlink({ sessionId: this.session.id });
            this.startPoll();
        } catch (e) {
            this.loading = false;
            this.fail("Unlink could not start", e);
        }
    }

    async confirmDeploy() {
        if (!(await this.productionConfirmed("deploy the ticked CREATE and UPDATE rows"))) {
            return;
        }
        this.showConfirm = false;
        this.loading = true;
        this.activeTab = "results";
        this.setBanner("info", "Deploying", "Applying ticked CREATE and UPDATE rows on " + this.aliasFor(this.targetId) + ".");
        try {
            this.session = await startDeploy({ sessionId: this.session.id });
            this.startPoll();
        } catch (e) {
            this.loading = false;
            this.fail("Deploy could not start", e);
        }
    }

    setBanner(tone, title, message) {
        this.banner = { tone, title, message };
        this.scheduleBannerClear(tone, title);
    }

    scheduleBannerClear(tone, title) {
        if (this.bannerTimer) {
            window.clearTimeout(this.bannerTimer);
            this.bannerTimer = null;
        }
        const heading = (title || "").toLowerCase();
        const inProgress = tone === "info" && (heading.indexOf("deploying") >= 0 || heading.indexOf("unlinking") >= 0);
        if (inProgress) {
            return;
        }
        const ms = tone === "error" ? 6000 : 4000;
        this.bannerTimer = window.setTimeout(() => {
            this.bannerTimer = null;
            this.banner = null;
        }, ms);
    }

    clearBanner() {
        if (this.bannerTimer) {
            window.clearTimeout(this.bannerTimer);
            this.bannerTimer = null;
        }
        this.banner = null;
    }

    fail(title, error) {
        const message = this.friendly(this.err(error));
        this.setBanner("error", title, message);
        this.toast(title, message, "error");
    }

    isAuthError(error) {
        const lower = this.err(error).toLowerCase();
        return (
            lower.includes("session expired") ||
            lower.includes("unauthorized") ||
            lower.includes("invalid_session") ||
            lower.includes("invalid_grant") ||
            lower.includes("not authorized") ||
            lower.includes("authentication")
        );
    }

    noteAuthFailure(connectionId, message) {
        if (!connectionId) {
            return;
        }
        const host = this.connections.find((row) => row.id === connectionId && row.isHost);
        if (host) {
            return;
        }
        this.authFailedById = { ...this.authFailedById, [connectionId]: true };
        this.connections = this.connections.map((row) => {
            if (row.id !== connectionId) {
                return row;
            }
            return {
                ...row,
                tokenValid: false,
                needsReauth: true,
                status: "Expired",
                lastError: message || row.lastError || "session expired"
            };
        });
    }

    clearAuthFailure(connectionId) {
        if (!connectionId || !this.authFailedById[connectionId]) {
            return;
        }
        const next = { ...this.authFailedById };
        delete next[connectionId];
        this.authFailedById = next;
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
        return e.message || "";
    }

    friendly(raw) {
        const text = (raw || "").trim();
        const lower = text.toLowerCase();
        if (lower.includes("alias is required")) {
            return "Alias never reached the server. Use Add org, enter an alias, then Connect again after a hard refresh.";
        }
        if (lower.includes("session expired") || lower.includes("unauthorized") || lower.includes("invalid_session")) {
            return "That org session expired. Open Org status and click Reauthorise org. Paste a fresh Access Token and Instance URL from sf org display, then Connect with access token. You can also choose Log in to this org.";
        }
        if (lower.includes("no unused dfo") || lower.includes("skip-no-shell")) {
            return "ConditionData was saved. A dedicated Lightning Ruleset shell was not available, so Compare may still show a stale rule until one is minted (Save Rule in the designer).";
        }
        if (lower.includes("no such column")) {
            return "That org is missing a DRO field. Refresh and Compare again — optional columns are skipped automatically.";
        }
        if (lower.includes("not authorized") || lower.includes("not connected")) {
            return "That org is not connected. Open Org status → Authorize. Paste Access Token and Instance URL from sf org display, then Connect with access token. You can also choose Log in to this org.";
        }
        if (lower.includes("duplicate_value") || lower.includes("duplicates value")) {
            return "That " + this.keyLabel + " already exists on the target. The latest app reuses that record instead of inserting a second one. Compare again, then Deploy.";
        }
        if (lower.includes("name is not editable")) {
            return "Fulfillment Workspace Item Name is an auto-number and cannot be set. Hard-refresh Workspace Deployer and deploy again.";
        }
        if (lower.includes("integrationdefinitionnameid")) {
            return "This Callout step needs IntegrationProviderDef on the target org. The latest app copies it by DeveloperName. Compare again, then Deploy.";
        }
        if (lower.includes("too many soql queries")) {
            return "Select All hit the Salesforce 200-SOQL limit in one job. Hard-refresh, Compare, then Deploy selected — the app now applies rows in chained batches.";
        }
        if (lower.includes("was not found")) {
            return 'Workspace "' + (this.workspaceName || "") + '" was not found on the source org.';
        }
        if (lower.includes("different")) {
            return "Source and target must be two different orgs.";
        }
        if (lower.includes("access token") && lower.includes("required")) {
            return "Instance URL and Access Token are both required. Copy them from sf org display — not from this chat.";
        }
        if (!text) {
            return "Something went wrong. Open Org status → Authorize, paste Access Token and Instance URL from sf org display, then Compare again.";
        }
        return text;
    }
}