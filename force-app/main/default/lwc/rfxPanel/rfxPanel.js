import { LightningElement, api } from 'lwc';
import { ShowToastEvent } from 'lightning/platformShowToastEvent';
import { notifyRecordUpdateAvailable } from 'lightning/uiRecordApi';
import getState from '@salesforce/apex/RfxPanelController.getState';
import run from '@salesforce/apex/RfxPanelController.run';
import catalogStatus from '@salesforce/apex/RfxPanelController.catalogStatus';
import syncCatalog from '@salesforce/apex/RfxPanelController.syncCatalog';
import approveAllDemo from '@salesforce/apex/RfxPanelController.approveAllDemo';

const POLL_MS = 5000;
const STATUS_BADGE = {
    Error: 'slds-theme_error',
    Built: 'slds-theme_success',
    'Items ready': 'slds-theme_info',
    'In approval': 'slds-theme_info'
};

export default class RfxPanel extends LightningElement {
    @api recordId;
    state;
    error;
    starting = false;
    catalog;
    syncing = false;
    approving = false;
    timer;
    catalogTimer;
    disconnected = false;
    loadSeq = 0;
    startedAction;

    connectedCallback() {
        this.disconnected = false;
        this.load();
    }

    disconnectedCallback() {
        this.disconnected = true;
        clearTimeout(this.timer);
        clearTimeout(this.catalogTimer);
    }

    async load() {
        clearTimeout(this.timer);
        const seq = ++this.loadSeq;
        try {
            const next = await getState({ opportunityId: this.recordId });
            if (seq !== this.loadSeq) {
                return; // a newer load or a start() superseded this response
            }
            const wasBusy = this.state && this.state.busy;
            this.state = next;
            this.error = undefined;
            this.loadCatalog();
            if (this.state.busy) {
                this.timer = setTimeout(() => this.load(), POLL_MS);
            } else if (wasBusy || this.startedAction) {
                // A job just finished: refresh the record page so fields and the RFx Questions list update.
                notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
                const action = this.startedAction;
                this.startedAction = undefined; // consume the transition exactly once
                this.showCompletionToast(action);
            }
        } catch (e) {
            if (seq === this.loadSeq) {
                this.error = e?.body?.message || e?.message || 'Could not load the RFx status.';
            }
        }
    }

    showCompletionToast(action) {
        const s = this.state;
        if (s.status === 'Error') {
            this.dispatchEvent(
                new ShowToastEvent({ title: 'RFx job failed', message: s.lastError, variant: 'error', mode: 'sticky' })
            );
        } else if (s.status === 'Items ready' && action === 'retag') {
            const clean = s.fallbackCount === 0;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'Offerings retagged',
                    message: s.lastError,
                    variant: clean ? 'success' : 'warning',
                    mode: clean ? 'dismissible' : 'sticky'
                })
            );
        } else if (s.status === 'Items ready') {
            const clean = !s.lastError;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: 'RFx questions ready',
                    message: clean ? 'All questions were read and tagged.' : s.lastError,
                    variant: clean ? 'success' : 'warning',
                    mode: clean ? 'dismissible' : 'sticky'
                })
            );
        }
    }
    /** Loads the catalog line; while a sync is Running, polls every POLL_MS until it is not. */
    async loadCatalog() {
        clearTimeout(this.catalogTimer);
        try {
            this.catalog = await catalogStatus();
        } catch {
            this.catalog = undefined;
        }
        if (!this.disconnected && this.catalog && this.catalog.status === 'Running') {
            clearTimeout(this.catalogTimer);
            this.catalogTimer = setTimeout(() => this.loadCatalog(), POLL_MS);
        }
    }

    get catalogLine() {
        const c = this.catalog;
        if (!c) {
            return '';
        }
        if (!c.status) {
            return 'Catalog: never synced';
        }
        const when = c.startedAt ? new Date(c.startedAt).toLocaleString() : 'time unknown';
        return `Catalog: ${c.status}, ${c.activeCount ?? 0} offerings, ${when}`;
    }

    get catalogMessage() {
        return this.catalog && this.catalog.status ? this.catalog.message : undefined;
    }

    get showSync() {
        return this.catalog && this.catalog.canRun;
    }

    get syncDisabled() {
        return this.syncing || (this.catalog && this.catalog.status === 'Running');
    }

    async handleSyncCatalog() {
        this.syncing = true;
        try {
            const res = await syncCatalog();
            this.dispatchEvent(
                new ShowToastEvent({
                    title: res.success ? 'Started' : 'Not started',
                    message: res.message,
                    variant: res.success ? 'success' : 'warning'
                })
            );
        } catch (e) {
            this.dispatchEvent(
                new ShowToastEvent({ title: 'Error', message: e?.body?.message || e?.message, variant: 'error', mode: 'sticky' })
            );
        } finally {
            this.syncing = false;
            await this.loadCatalog();
        }
    }

    get counts() {
        return this.state ? this.state.counts.map((c) => ({ key: c.status, label: `${c.total} ${c.status}` })) : [];
    }

    get hasCounts() {
        return this.counts.length > 0;
    }

    get badgeClass() {
        const theme = this.state ? STATUS_BADGE[this.state.status] || '' : '';
        return `slds-badge ${theme}`;
    }

    get disabled() {
        return !this.state || this.state.busy || !this.state.canRun || this.starting;
    }

    get showRunnerNote() {
        return this.state && !this.state.canRun;
    }

    handleRead() {
        this.start('read');
    }

    handleDraft() {
        this.start('draft');
    }

    handleRetag() {
        this.start('retag');
    }

    get showRetag() {
        return this.state && this.state.canRun && this.state.status === 'Items ready' && this.state.fallbackCount > 0;
    }

    handleBuild() {
        this.start('build');
    }

    get approveDisabled() {
        return !this.state || this.state.busy || this.starting;
    }

    /** DEMO ONLY: approves every drafted question on this Opportunity. */
    async handleApproveAll() {
        this.starting = true;
        this.approving = true;
        try {
            const res = await approveAllDemo({ opportunityId: this.recordId });
            this.dispatchEvent(
                new ShowToastEvent({
                    title: res.approved > 0 ? 'Approved' : 'Nothing approved',
                    message: res.message,
                    variant: res.success ? 'success' : 'warning',
                    mode: res.success ? 'dismissible' : 'sticky'
                })
            );
        } catch (e) {
            this.dispatchEvent(
                new ShowToastEvent({ title: 'Error', message: e?.body?.message || e?.message, variant: 'error', mode: 'sticky' })
            );
        } finally {
            this.starting = false;
            await this.load();
            this.approving = false;
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        }
    }

    handleRefresh() {
        this.load();
    }

    async start(action) {
        this.starting = true;
        this.startedAction = undefined;
        this.loadSeq++; // invalidate any load already in flight
        try {
            const res = await run({ opportunityId: this.recordId, action });
            this.loadSeq++; // also invalidate loads begun while run was in flight
            this.startedAction = res.success === true ? action : undefined;
            this.dispatchEvent(
                new ShowToastEvent({
                    title: res.success ? 'Started' : 'Not started',
                    message: res.message,
                    variant: res.success ? 'success' : 'warning',
                    mode: res.success ? 'dismissible' : 'sticky'
                })
            );
        } catch (e) {
            this.startedAction = undefined;
            this.dispatchEvent(
                new ShowToastEvent({ title: 'Error', message: e?.body?.message || e?.message, variant: 'error', mode: 'sticky' })
            );
        } finally {
            this.starting = false;
            await this.load();
            notifyRecordUpdateAvailable([{ recordId: this.recordId }]);
        }
    }
}