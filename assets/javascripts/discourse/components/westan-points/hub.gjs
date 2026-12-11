import Component from "@glimmer/component";
import { concat } from "@ember/helper";
import { action } from "@ember/object";
import { on } from "@ember/modifier";
import { service } from "@ember/service";
import { tracked } from "@glimmer/tracking";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import userSearch from "discourse/lib/user-search";
import dIcon from "discourse/helpers/d-icon";
import { ajax } from "discourse/lib/ajax";
import { extractError, popupAjaxError } from "discourse/lib/ajax-error";

export default class WestanPointsHub extends Component {
  @service currentUser;
  @service router;

  @tracked data = this.args.model;
  @tracked activeSection = "history";
  @tracked transferDraft = { username: "", amount: "", description: "" };
  @tracked transferRequestId = null;
  @tracked transferMessage = "";
  @tracked historyFilter = "all";
  @tracked historyBusy = false;
  historyGeneration = 0;
  @tracked isBusy = false;
  @tracked showInfo = false;
  @tracked adminMessage = "";
  @tracked transferStep = "form";
  @tracked reviewedTransfer = null;
  @tracked selectedRecipient = null;
  @tracked recipientResults = [];
  @tracked recipientBusy = false;
  @tracked recipientError = "";
  @tracked recipientSearchOpen = false;
  @tracked recipientIndex = -1;
  @tracked transferUncertain = false;
  @tracked transferRefreshWarning = "";
  @tracked transferReceipt = null;
  recipientGeneration = 0;
  @tracked editingRewardId = null;
  @tracked rewardDraft = this.emptyRewardDraft();
  @tracked adjustment = { username: "", amount: 0, description: "" };
  @tracked balanceHidden = this.loadBalanceHidden();
  @tracked searchOpen = false;
  @tracked searchQuery = "";
  @tracked claimingSocialId = null;
  @tracked socialFeedback = "";
  filterPillCleanup = null;

  loadBalanceHidden() {
    try {
      return typeof window !== "undefined" && window.localStorage?.getItem("westan_points_balance_hidden") === "1";
    } catch {
      return false;
    }
  }

  emptyRewardDraft() {
    return {
      title: "",
      description: "",
      cost: 100,
      stock: "",
      image_url: "",
      fulfillment_instructions: "",
      sort_order: 0,
      reward_type: "manual",
      duration_days: 7,
      enabled: true,
    };
  }

  get wallet() {
    return this.data.wallet || { balance: 0, lifetime_earned: 0, lifetime_spent: 0 };
  }

  get rules() {
    return this.data.rules || {};
  }

  get isMultiplierEligible() {
    return Boolean(this.data.is_multiplier_eligible);
  }

  get transferAllowance() { return this.data.transfer_allowance; }
  get maxTransferAmount() {
    return Math.min(this.wallet.balance, this.transferAllowance?.remaining ?? this.wallet.balance);
  }

  get nextExpiration() {
    return this.wallet.next_expiration;
  }

  get nextExpirationLabel() {
    const value = this.nextExpiration?.expires_at;
    if (!value) {
      return "";
    }

    return new Intl.DateTimeFormat("pt-BR", {
      day: "2-digit",
      month: "long",
    }).format(new Date(value));
  }

  get userDisplayName() {
    return this.currentUser?.name || this.currentUser?.username || "Membro";
  }

  get canManage() {
    return Boolean(
      (this.currentUser?.admin || this.currentUser?.moderator) && (this.data.can_manage || this.data.admin)
    );
  }

  get isVipRewardDraft() {
    return this.rewardDraft.reward_type === "vip_group_access";
  }

  get isManualRewardDraft() {
    return !this.isVipRewardDraft;
  }

  get rewardRows() {
    return (this.data.rewards || []).map((reward) => ({
      ...reward,
      disabled: this.isBusy || !reward.can_redeem,
      stock_label: reward.automatic_fulfillment
        ? `VIP automático · ${reward.duration_days} dias`
        : reward.stock === null
          ? "Ilimitado"
          : `${reward.stock} disponível(is)`,
    }));
  }

  get transactions() {
    return (this.data.transactions || []).map((item) => ({
      ...item,
      amount_label: `${item.amount > 0 ? "+" : ""}${item.amount}`,
      amount_class: item.amount >= 0 ? "is-positive" : "is-negative",
      date_label: this.formatDate(item.created_at),
      icon: item.amount > 0 ? "arrow-down" : "arrow-up",
      origin_label: item.origin === "member" ? `@${item.counterparty_username}` : "Sistema Westan",
      status_label: item.reversed ? "Anulado" : "Concluído",
    }));
  }

  get userAvatarUrl() {
    return this.currentUser?.avatar_template?.replace("{size}", "96");
  }

  get formattedBalance() {
    return new Intl.NumberFormat("pt-BR").format(this.wallet.balance);
  }

  get formattedEarned() {
    return new Intl.NumberFormat("pt-BR").format(this.wallet.lifetime_earned || 0);
  }

  get formattedSpent() {
    return new Intl.NumberFormat("pt-BR").format(this.wallet.lifetime_spent || 0);
  }

  get latestTransaction() {
    return this.transactions[0] || null;
  }

  get filteredTransactions() {
    const q = this.searchQuery.trim().toLowerCase();
    if (!q) {
      return this.transactions;
    }
    return this.transactions.filter((item) =>
      [item.description, item.origin_label, item.note, item.amount_label]
        .filter(Boolean)
        .some((field) => String(field).toLowerCase().includes(q))
    );
  }

  get multiplierLabel() {
    return this.isMultiplierEligible ? `${this.rules.vip_multiplier || 2}x VIP` : "1x Padrão";
  }

  get socialMissions() {
    return (this.data.social_missions || []).map((mission) => ({
      ...mission,
      isTwitter: mission.id === "twitter",
      isInstagram: mission.id === "instagram",
      isBluesky: mission.id === "bluesky",
      isTiktok: mission.id === "tiktok",
      isThreads: mission.id === "threads",
      isClaiming: this.claimingSocialId === mission.id,
      disabled: Boolean(mission.claimed) || this.claimingSocialId === mission.id,
    }));
  }

  get hasSocialMissions() {
    return this.socialMissions.some(
      (mission) => Number(mission.amount || 0) > 0 && !mission.claimed
    );
  }

  get socialBonusAmount() {
    return this.rules.social_bonus_amount ?? 10;
  }

  @action
  async claimSocialMission(event) {
    const platform = event.currentTarget?.dataset?.platform;
    const mission = this.socialMissions.find((item) => item.id === platform);
    if (!mission || mission.disabled) {
      return;
    }

    if (mission.url && typeof window !== "undefined" && typeof window.open === "function") {
      window.open(mission.url, "_blank", "noopener,noreferrer");
    }

    this.claimingSocialId = platform;
    this.socialFeedback = "";
    try {
      const result = await ajax("/westan/pontos/social-follow", {
        type: "POST",
        data: { platform },
      });
      if (this.isDestroying || this.isDestroyed) {
        return;
      }
      const nextTransactions =
        result.transaction &&
        !(this.data.transactions || []).some((tx) => tx.id === result.transaction.id)
          ? [result.transaction, ...(this.data.transactions || [])]
          : this.data.transactions || [];
      this.data = {
        ...this.data,
        wallet: result.wallet || this.data.wallet,
        social_missions: result.social_missions || this.data.social_missions,
        transactions: nextTransactions,
      };
      this.socialFeedback = result.already_claimed
        ? `Você já resgatou os pontos de ${mission.label}.`
        : `+${mission.amount} pontos creditados por seguir no ${mission.label}!`;
    } catch (error) {
      popupAjaxError(error);
    } finally {
      if (!this.isDestroying && !this.isDestroyed) {
        this.claimingSocialId = null;
      }
    }
  }

  @action
  toggleBalanceHidden() {
    this.balanceHidden = !this.balanceHidden;
    try {
      window.localStorage?.setItem("westan_points_balance_hidden", this.balanceHidden ? "1" : "0");
    } catch {
      // Ignore storage failures in restricted contexts.
    }
  }

  @action
  setupFilterPill(container) {
    this.teardownFilterPill();
    if (!container || typeof window === "undefined") {
      return;
    }

    let frame = 0;
    let previous = null;
    let pointerTarget = null;
    let pointerTime = 0;

    const place = (active, animate) => {
      if (!active || active.offsetWidth === 0) {
        container.removeAttribute("data-wp-pill");
        return;
      }
      const listRect = container.getBoundingClientRect();
      const activeRect = active.getBoundingClientRect();
      const x = activeRect.left - listRect.left + container.scrollLeft - container.clientLeft;
      const y = activeRect.top - listRect.top + container.scrollTop - container.clientTop;
      container.toggleAttribute("data-wp-pill-moving", Boolean(animate));
      container.style.setProperty("--wp-pill-x", `${x}px`);
      container.style.setProperty("--wp-pill-y", `${y}px`);
      container.style.setProperty("--wp-pill-width", `${activeRect.width}px`);
      container.style.setProperty("--wp-pill-height", `${activeRect.height}px`);
      container.setAttribute("data-wp-pill", "");
    };

    const update = (isResize = false) => {
      frame = 0;
      if (!container.isConnected) {
        return;
      }
      const active = container.querySelector('button.is-active, button[aria-pressed="true"]');
      const key = active?.dataset?.filter || null;
      const changed = key !== previous;
      const now = typeof performance !== "undefined" ? performance.now() : Date.now();
      const movedByPointer =
        !isResize && changed && previous && key === pointerTarget && now - pointerTime < 1500;
      place(active, movedByPointer);
      if (movedByPointer) {
        pointerTarget = null;
      }
      previous = key;
    };

    const schedule = (isResize = false) => {
      if (frame) {
        return;
      }
      if (typeof requestAnimationFrame === "function") {
        frame = requestAnimationFrame(() => update(isResize));
      } else {
        update(isResize);
      }
    };

    const onPointerDown = (event) => {
      const btn = event.target?.closest?.("button[data-filter]");
      if (btn) {
        pointerTarget = btn.dataset.filter;
        pointerTime = typeof performance !== "undefined" ? performance.now() : Date.now();
      }
    };

    const onKeyDown = () => {
      pointerTarget = null;
    };

    const observer =
      typeof MutationObserver !== "undefined"
        ? new MutationObserver(() => schedule(false))
        : null;
    observer?.observe(container, {
      childList: true,
      subtree: true,
      attributes: true,
      attributeFilter: ["aria-pressed", "class"],
    });

    const resize =
      typeof ResizeObserver !== "undefined"
        ? new ResizeObserver(() => schedule(true))
        : null;
    resize?.observe(container);

    container.addEventListener("pointerdown", onPointerDown, { passive: true });
    container.addEventListener("keydown", onKeyDown);

    update(false);

    this.filterPillCleanup = () => {
      if (frame && typeof cancelAnimationFrame === "function") {
        cancelAnimationFrame(frame);
      }
      observer?.disconnect();
      resize?.disconnect();
      container.removeEventListener("pointerdown", onPointerDown);
      container.removeEventListener("keydown", onKeyDown);
      this.filterPillCleanup = null;
    };
  }

  teardownFilterPill() {
    this.filterPillCleanup?.();
  }

  @action
  toggleSearch() {
    this.searchOpen = !this.searchOpen;
    if (!this.searchOpen) {
      this.searchQuery = "";
    }
  }

  @action
  updateSearchQuery(event) {
    this.searchQuery = event.target.value;
    if (this.searchQuery.trim() && this.activeSection !== "history") {
      this.activeSection = "history";
    }
  }

  @action
  clearSearch() {
    this.searchQuery = "";
    this.searchOpen = false;
  }

  @action
  openTransferSection() {
    this.activeSection = "transfer";
  }

  get isTransferSection() {
    return this.activeSection === "transfer";
  }

  get transferTabClass() {
    return this.isTransferSection ? "is-active" : "";
  }

  get historyFilters() {
    return [
      { id: "all", label: "Tudo" },
      { id: "incoming", label: "Entradas" },
      { id: "outgoing", label: "Saídas" },
      { id: "transfers", label: "Transferências" },
    ].map((filter) => ({ ...filter, selected: filter.id === this.historyFilter }));
  }

  get isConfigPage() { return Boolean(this.args.configMode && this.canManage); }
  get isTransferForm() { return this.transferStep === "form"; }
  get isTransferSuccess() { return this.transferStep === "success"; }
  get isTransferError() { return this.transferStep === "error"; }
  get transferReceiptDate() { return this.formatDate(this.transferReceipt?.created_at); }
  get recipientOptions() {
    return this.recipientResults.map((user, index) => ({
      ...user, optionId: `wp-recipient-option-${index}`, highlighted: index === this.recipientIndex,
    }));
  }
  get recipientActiveId() {
    return this.recipientSearchOpen && this.recipientIndex >= 0 ? `wp-recipient-option-${this.recipientIndex}` : undefined;
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.recipientGeneration++;
    this.teardownFilterPill();
    this.infoDialog?.close();
  }

  @action
  updateTransfer(event) {
    this.transferDraft = { ...this.transferDraft, [event.target.dataset.field]: event.target.value };
    this.transferRequestId = null;
    this.transferMessage = "";
    if (event.target.dataset.field === "username") {
      this.selectedRecipient = null;
      this.searchRecipients(event.target.value);
    }
  }

  async searchRecipients(value) {
    const generation = ++this.recipientGeneration;
    const term = value.trim().replace(/^@/, "");
    this.recipientResults = [];
    this.recipientIndex = -1;
    this.recipientError = "";
    this.recipientSearchOpen = Boolean(term);
    this.recipientBusy = Boolean(term);
    if (!term) { return; }
    try {
      const results = await userSearch({
        term, includeGroups: false, includeStagedUsers: false,
        exclude: [this.currentUser?.username], limit: 6,
      });
      if (generation !== this.recipientGeneration || this.isDestroying || this.isDestroyed) { return; }
      this.recipientResults = (Array.isArray(results) ? results : results?.users || [])
        .filter(user => user.id > 0 && user.username?.toLowerCase() !== this.currentUser?.username?.toLowerCase())
        .map(user => ({ id: user.id, username: user.username, name: user.name || user.username,
          avatar: user.avatar_template?.replace("{size}", "48") }));
      this.recipientIndex = this.recipientResults.length ? 0 : -1;
      if (!this.recipientResults.length) { this.recipientError = "Nenhum membro encontrado. Confira o nome ou tente novamente."; }
    } catch {
      if (generation === this.recipientGeneration) { this.recipientError = "Não foi possível buscar os membros. Tente digitar novamente."; }
    } finally {
      if (generation === this.recipientGeneration && !this.isDestroying && !this.isDestroyed) { this.recipientBusy = false; }
    }
  }

  @action
  keepRecipientFocus(event) { event.preventDefault(); }

  @action
  selectRecipient(event) {
    this.chooseRecipient(this.recipientResults.find(user => user.username === event.currentTarget.dataset.username));
  }

  chooseRecipient(user) {
    if (!user) { return; }
    this.selectedRecipient = user;
    this.transferDraft = { ...this.transferDraft, username: user.username };
    this.transferRequestId = null;
    this.transferMessage = "";
    this.recipientGeneration++;
    this.recipientSearchOpen = false;
    this.recipientBusy = false;
  }

  @action
  recipientKeydown(event) {
    if (event.key === "Escape") {
      this.recipientGeneration++;
      this.recipientSearchOpen = false;
      this.recipientBusy = false;
      event.preventDefault();
    } else if (["ArrowDown", "ArrowUp"].includes(event.key) && this.recipientResults.length) {
      event.preventDefault();
      this.recipientSearchOpen = true;
      const delta = event.key === "ArrowDown" ? 1 : -1;
      this.recipientIndex = (this.recipientIndex + delta + this.recipientResults.length) % this.recipientResults.length;
    } else if (event.key === "Enter" && this.recipientSearchOpen && this.recipientIndex >= 0) {
      event.preventDefault();
      this.chooseRecipient(this.recipientResults[this.recipientIndex]);
    }
  }

  @action
  closeRecipientSearch() { this.recipientSearchOpen = false; }

  @action
  focusTransferStage(element) { element.focus({ preventScroll: true }); }

  @action
  submitTransfer(event) {
    event.preventDefault();
    if (this.isBusy || !this.isTransferForm) { return; }
    const amount = Number(this.transferDraft.amount);
    const recipient = this.selectedRecipient;
    if (!recipient || recipient.username !== this.transferDraft.username) {
      this.transferMessage = "Selecione o destinatário nos resultados da busca.";
      return;
    }
    if (!Number.isSafeInteger(amount) || amount <= 0 || amount > Math.min(this.wallet.balance, 2147483647)) {
      this.transferMessage = "Informe um valor inteiro, maior que zero e dentro do seu saldo.";
      return;
    }
    if (this.transferAllowance && amount > this.transferAllowance.remaining) {
      this.transferMessage = `Você ainda pode enviar ${this.transferAllowance.remaining} pontos neste mês (limite de ${this.transferAllowance.limit}).`;
      return;
    }
    this.reviewedTransfer = {
      username: recipient.username, amount, description: this.transferDraft.description.trim(),
      name: recipient.name, avatar: recipient.avatar,
    };
    this.transferMessage = "";
    this.transferStep = "review";
  }

  @action
  cancelTransfer() {
    if (this.isBusy || this.transferUncertain) { return; }
    this.transferStep = "form";
    this.transferMessage = "";
  }

  @action
  async confirmTransfer() {
    if (this.isBusy || !this.reviewedTransfer || !["review", "error"].includes(this.transferStep)) { return; }
    this.transferRequestId ||= crypto.randomUUID();
    const { username, amount, description } = this.reviewedTransfer;
    this.isBusy = true;
    this.transferMessage = "";
    this.transferRefreshWarning = "";
    try {
      const result = await ajax("/westan/pontos/transfer", {
        type: "POST", data: { username, amount, description, request_id: this.transferRequestId },
      });
      if (this.isDestroying || this.isDestroyed) { return; }
      this.data = { ...this.data, wallet: result.wallet, transfer_allowance: result.transfer_allowance || this.transferAllowance };
      this.transferReceipt = result.transaction || null;
      this.transferStep = "success";
      this.transferUncertain = false;
      this.transferMessage = `${amount} pontos enviados para @${username}.`;
      // Failure to reload history must never turn a completed transfer into an error.
      try { await this.refresh(); }
      catch { this.transferRefreshWarning = "Transferência concluída. O extrato será atualizado quando você recarregar a página."; }
    } catch (error) {
      if (this.isDestroying || this.isDestroyed) { return; }
      const allowance = error?.jqXHR?.responseJSON?.transfer_allowance;
      if (allowance) { this.data = { ...this.data, transfer_allowance: allowance }; }
      const status = error?.jqXHR?.status ?? error?.status;
      this.transferUncertain = !status || status >= 500;
      this.transferStep = "error";
      this.transferMessage = this.transferUncertain
        ? "Não foi possível confirmar o resultado com o servidor. Tente novamente para consultar ou concluir a mesma transferência, sem duplicar o envio."
        : extractError(error) || "Não foi possível transferir os pontos. Confira os dados e tente novamente.";
    } finally {
      if (!this.isDestroying && !this.isDestroyed) { this.isBusy = false; }
    }
  }

  @action
  newTransfer() {
    if (this.isBusy || !this.isTransferSuccess) { return; }
    this.transferDraft = { username: "", amount: "", description: "" };
    this.selectedRecipient = null;
    this.reviewedTransfer = null;
    this.transferRequestId = null;
    this.transferMessage = "";
    this.transferRefreshWarning = "";
    this.recipientResults = [];
    this.transferReceipt = null;
    this.transferStep = "form";
  }

  @action
  async changeHistoryFilter(event) {
    this.historyFilter = event.currentTarget.dataset.filter;
    await this.fetchHistory(false);
  }

  @action
  async loadMoreHistory() {
    if (this.historyBusy || !this.data.next_cursor) { return; }
    await this.fetchHistory(true);
  }

  async fetchHistory(append) {
    const generation = ++this.historyGeneration;
    this.historyBusy = true;
    try {
      const result = await ajax("/westan/pontos/transactions", {
        data: { filter: this.historyFilter, before: append ? this.data.next_cursor : undefined },
      });
      if (generation !== this.historyGeneration) { return; }
      this.data = { ...this.data, ...result,
        transactions: append ? [...this.data.transactions, ...result.transactions] : result.transactions };
    } catch (error) {
      popupAjaxError(error);
    } finally {
      if (generation === this.historyGeneration) { this.historyBusy = false; }
    }
  }

  get redemptions() {
    return (this.data.redemptions || []).map((item) => {
      const vipGrant = item.vip_grant;
      return {
        ...item,
        status_label: vipGrant
          ? vipGrant.active
            ? "VIP ativo"
            : "Finalizado"
          : this.statusLabel(item.status),
        status_class: vipGrant?.active ? "is-approved" : `is-${item.status}`,
        date_label: this.formatDate(item.created_at),
        detail_label: vipGrant
          ? `${item.cost} pontos · acesso até ${this.formatDateOnly(vipGrant.expires_at)}`
          : `${this.formatDate(item.created_at)} · ${item.cost} pontos`,
      };
    });
  }

  get adminRewards() {
    return this.data.admin?.rewards || [];
  }

  get rewardSubmitLabel() {
    return this.editingRewardId ? "Salvar benefício" : "Criar benefício";
  }

  get adminRedemptions() {
    return (this.data.admin?.redemptions || []).map((item) => ({
      ...item,
      status_label: this.statusLabel(item.status),
      status_class: `is-${item.status}`,
      date_label: this.formatDate(item.created_at),
      is_pending: item.status === "pending",
      is_approved: item.status === "approved",
    }));
  }

  get rewardsTabClass() {
    return this.activeSection === "rewards" ? "is-active" : "";
  }

  get historyTabClass() {
    return this.activeSection === "history" ? "is-active" : "";
  }

  get redemptionsTabClass() {
    return this.activeSection === "redemptions" ? "is-active" : "";
  }

  get isRewardsSection() {
    return this.activeSection === "rewards";
  }

  get isHistorySection() {
    return this.activeSection === "history";
  }

  get isRedemptionsSection() {
    return this.activeSection === "redemptions";
  }

  get showGames() {
    return Boolean(this.data.games?.visible);
  }

  get isGamesSection() {
    return this.showGames && this.activeSection === "games";
  }

  get gamesTabClass() {
    return this.isGamesSection ? "is-active" : "";
  }

  get gamesSummary() {
    return this.withGameLabels(this.data.games || {});
  }

  get gameRows() {
    return (this.data.games?.games || []).map((game) => this.withGameLabels(game));
  }

  withGameLabels(item) {
    const format = (value) => new Intl.NumberFormat("pt-BR").format(value);
    const won = Number(item.won || 0);
    const lost = Number(item.lost || 0);
    const net = Number(item.net || 0);
    const plays = Number(item.plays || 0);
    const sign = net > 0 ? "+" : net < 0 ? "−" : "";

    return {
      ...item,
      won_label: won > 0 ? `+${format(won)}` : "0",
      lost_label: lost > 0 ? `−${format(lost)}` : "0",
      net_label: `${sign}${format(Math.abs(net))}`,
      net_class: net > 0 ? "is-positive" : net < 0 ? "is-negative" : "",
      plays_label: `${format(plays)} ${plays === 1 ? "jogada" : "jogadas"}`,
    };
  }

  formatDate(value) {
    if (!value) {
      return "";
    }
    return new Intl.DateTimeFormat("pt-BR", {
      day: "2-digit",
      month: "short",
      hour: "2-digit",
      minute: "2-digit",
    }).format(new Date(value));
  }

  formatDateOnly(value) {
    if (!value) {
      return "";
    }
    return new Intl.DateTimeFormat("pt-BR", {
      day: "2-digit",
      month: "long",
      year: "numeric",
    }).format(new Date(value));
  }

  statusLabel(status) {
    return {
      pending: "Pendente",
      approved: "Aprovada",
      fulfilled: "Entregue",
      rejected: "Recusada",
    }[status] || status;
  }

  async refresh() {
    this.historyGeneration++;
    this.historyFilter = "all";
    this.historyBusy = false;
    const data = await ajax(this.args.configMode ? "/westan/pontos/admin/config" : "/westan/pontos");
    if (!this.isDestroying && !this.isDestroyed) { this.data = data; }
  }

  @action
  selectSection(event) {
    this.activeSection = event.currentTarget.dataset.section;
  }

  @action
  toggleInfo() {
    if (this.infoDialog?.open) { this.infoDialog.close(); this.showInfo = false; }
    else { this.showInfo = true; }
  }

  @action
  openConfig() { this.router.transitionTo("westan-points-config"); }

  @action
  backToPoints() { this.router.transitionTo("westan-points"); }

  @action
  openInfoDialog(element) { this.infoDialog = element; element.showModal(); }

  @action
  closeInfo() {
    if (!this.isDestroying && !this.isDestroyed) { this.showInfo = false; }
    this.infoDialog = null;
  }

  @action
  dismissInfoBackdrop(event) {
    if (event.target === this.infoDialog) {
      const rect = this.infoDialog.getBoundingClientRect();
      if (event.clientX < rect.left || event.clientX > rect.right || event.clientY < rect.top || event.clientY > rect.bottom) {
        this.infoDialog.close();
      }
    }
  }

  @action
  async redeem(event) {
    const rewardId = Number(event.currentTarget.dataset.rewardId);
    const reward = this.rewardRows.find((item) => item.id === rewardId);
    if (!reward || reward.disabled) {
      return;
    }
    const automaticMessage = reward.automatic_fulfillment
      ? ` O acesso VIP por ${reward.duration_days} dias será ativado imediatamente.`
      : "";
    if (
      !window.confirm(
        `Trocar ${reward.cost} pontos por “${reward.title}”?${automaticMessage}`
      )
    ) {
      return;
    }

    this.isBusy = true;
    try {
      await ajax("/westan/pontos/redeem", {
        type: "POST",
        data: { reward_id: rewardId },
      });
      await this.refresh();
      this.activeSection = "redemptions";
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.isBusy = false;
    }
  }

  @action
  updateRewardDraft(event) {
    const field = event.currentTarget.dataset.field;
    const value = event.target.type === "checkbox" ? event.target.checked : event.target.value;
    this.rewardDraft = { ...this.rewardDraft, [field]: value };
  }

  @action
  async createReward(event) {
    event.preventDefault();
    this.isBusy = true;
    try {
      const url = this.editingRewardId
        ? `/westan/pontos/admin/rewards/${this.editingRewardId}`
        : "/westan/pontos/admin/rewards";
      await ajax(url, {
        type: this.editingRewardId ? "PATCH" : "POST",
        data: this.rewardDraft,
      });
      this.adminMessage = "Benefício salvo.";
      this.editingRewardId = null;
      this.rewardDraft = this.emptyRewardDraft();
      await this.refresh();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.isBusy = false;
    }
  }

  @action
  editReward(event) {
    const rewardId = Number(event.currentTarget.dataset.rewardId);
    const reward = this.adminRewards.find((item) => item.id === rewardId);
    if (!reward) {
      return;
    }
    this.editingRewardId = rewardId;
    this.rewardDraft = {
      title: reward.title,
      description: reward.description,
      cost: reward.cost,
      stock: reward.stock ?? "",
      image_url: reward.image_url || "",
      fulfillment_instructions: reward.fulfillment_instructions || "",
      sort_order: reward.sort_order || 0,
      reward_type: reward.reward_type || "manual",
      duration_days: reward.duration_days || 7,
      enabled: reward.enabled,
    };
  }

  @action
  cancelRewardEdit() {
    this.editingRewardId = null;
    this.rewardDraft = this.emptyRewardDraft();
  }

  @action
  async toggleReward(event) {
    const rewardId = Number(event.currentTarget.dataset.rewardId);
    const reward = this.adminRewards.find((item) => item.id === rewardId);
    if (!reward) {
      return;
    }
    this.isBusy = true;
    try {
      await ajax(`/westan/pontos/admin/rewards/${rewardId}`, {
        type: "PATCH",
        data: { ...reward, enabled: !reward.enabled },
      });
      await this.refresh();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.isBusy = false;
    }
  }

  @action
  async setRedemptionStatus(event) {
    const redemptionId = Number(event.currentTarget.dataset.redemptionId);
    const status = event.currentTarget.dataset.status;
    this.isBusy = true;
    try {
      await ajax(`/westan/pontos/admin/redemptions/${redemptionId}`, {
        type: "PATCH",
        data: { status },
      });
      await this.refresh();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.isBusy = false;
    }
  }

  @action
  updateAdjustment(event) {
    const field = event.currentTarget.dataset.field;
    this.adjustment = { ...this.adjustment, [field]: event.target.value };
  }

  @action
  async submitAdjustment(event) {
    event.preventDefault();
    this.isBusy = true;
    try {
      await ajax("/westan/pontos/admin/adjust", {
        type: "POST",
        data: this.adjustment,
      });
      this.adminMessage = "Ajuste de pontos aplicado.";
      this.adjustment = { username: "", amount: 0, description: "" };
      await this.refresh();
    } catch (error) {
      popupAjaxError(error);
    } finally {
      this.isBusy = false;
    }
  }

  <template>
    <main class="westan-points-shell">
      {{#if @configMode}}
        <header class="westan-points-config-header">
          <button type="button" {{on "click" this.backToPoints}}>← Voltar aos meus pontos</button>
          <h1>Configurações do Westan Pontos</h1>
          <p>Gerencie benefícios, solicitações e ajustes de saldo.</p>
        </header>
      {{else}}
      <header class="wp-wallet-shell">
        <div class="wp-wallet-card">
          <div class="wp-wallet-topbar">
            <div class="wp-account-pill">
              {{#if this.userAvatarUrl}}
                <img class="wp-account-pill__avatar" src={{this.userAvatarUrl}} alt="" />
              {{else}}
                <span class="wp-account-pill__fallback" aria-hidden="true">{{dIcon "coins"}}</span>
              {{/if}}
              <span class="wp-account-pill__meta">
                <strong>{{this.userDisplayName}}</strong>
                <small>Westan Pontos</small>
              </span>
              {{#if this.isMultiplierEligible}}
                <em class="wp-account-pill__vip">VIP {{this.rules.vip_multiplier}}x</em>
              {{/if}}
            </div>

            <div class="wp-wallet-top-actions">
              <div class={{if this.searchOpen "wp-wallet-search is-open" "wp-wallet-search"}}>
                {{#if this.searchOpen}}
                  <input
                    type="search"
                    class="wp-wallet-search__input"
                    placeholder="Buscar no extrato…"
                    aria-label="Buscar movimentações"
                    value={{this.searchQuery}}
                    {{on "input" this.updateSearchQuery}}
                  />
                {{/if}}
                <button
                  type="button"
                  class="wp-icon-btn"
                  aria-label={{if this.searchOpen "Fechar busca" "Buscar movimentações"}}
                  aria-expanded={{this.searchOpen}}
                  {{on "click" this.toggleSearch}}
                >
                  {{#if this.searchOpen}}
                    {{dIcon "xmark"}}
                  {{else}}
                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><circle cx="11" cy="11" r="8" /><path d="m21 21-4.3-4.3" /></svg>
                  {{/if}}
                </button>
              </div>

              <button
                type="button"
                class="wp-icon-btn"
                aria-label={{if this.balanceHidden "Mostrar valores" "Ocultar valores"}}
                title={{if this.balanceHidden "Mostrar valores" "Ocultar valores"}}
                aria-pressed={{this.balanceHidden}}
                {{on "click" this.toggleBalanceHidden}}
              >
                {{#if this.balanceHidden}}
                  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M9.88 9.88a3 3 0 1 0 4.24 4.24" /><path d="M10.73 5.08A10.43 10.43 0 0 1 12 5c7 0 10 7 10 7a13.16 13.16 0 0 1-1.67 2.68" /><path d="M6.61 6.61A13.526 13.526 0 0 0 2 12s3 7 10 7a9.74 9.74 0 0 0 5.39-1.61" /><line x1="2" x2="22" y1="2" y2="22" /></svg>
                {{else}}
                  <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7Z" /><circle cx="12" cy="12" r="3" /></svg>
                {{/if}}
              </button>

              {{#if this.canManage}}
                <button type="button" class="wp-icon-btn" aria-label="Gerenciar benefícios" title="Gerenciar benefícios" {{on "click" this.openConfig}}>
                  {{dIcon "gear"}}
                </button>
              {{/if}}

              <button type="button" class="wp-icon-btn" aria-label="Entenda os pontos" title="Entenda os pontos" {{on "click" this.toggleInfo}}>
                {{dIcon "circle-info"}}
              </button>
            </div>
          </div>

          <div class="wp-swap-embedded">
            <div class="wp-swap-grid">
              <div class="wp-swap-box">
                <div class="wp-swap-box__top">
                  <strong class="wp-swap-box__val" aria-live="polite">{{if this.balanceHidden "•••••" this.formattedBalance}}</strong>
                  <span class="wp-swap-chip">
                    <span class="wp-swap-chip__dot is-purple" aria-hidden="true">★</span>
                    <span>SALDO</span>
                  </span>
                </div>
                <div class="wp-swap-box__foot">
                  <span>Acumulados: {{if this.balanceHidden "•••" this.formattedEarned}} pts</span>
                  <span>Usados: {{if this.balanceHidden "•••" this.formattedSpent}} pts</span>
                </div>
                {{#if this.nextExpiration}}
                  <div class="wp-swap-box__expiration" role="status">
                    {{dIcon "clock-rotate-left"}}
                    <span><b>{{if this.balanceHidden "•••" this.nextExpiration.amount}} pontos</b> expiram em {{this.nextExpirationLabel}}</span>
                  </div>
                {{/if}}
              </div>

              <div class="wp-swap-box is-deep">
                <div class="wp-swap-box__top">
                  <strong class={{if this.latestTransaction (concat "wp-swap-box__val " this.latestTransaction.amount_class) "wp-swap-box__val"}}>
                    {{#if this.balanceHidden}}
                      •••
                    {{else if this.latestTransaction}}
                      {{this.latestTransaction.amount_label}}
                    {{else}}
                      0
                    {{/if}}
                  </strong>
                  <span class="wp-swap-chip">
                    <span class="wp-swap-chip__dot is-pink" aria-hidden="true">⚡</span>
                    <span>MOV.</span>
                  </span>
                </div>
                <div class="wp-swap-box__foot">
                  <span>{{if this.latestTransaction this.latestTransaction.description "Sem movimentações"}}</span>
                  <span>{{if this.latestTransaction this.latestTransaction.date_label "—"}}</span>
                </div>
              </div>
            </div>

            <div class="wp-swap-telemetry">
              {{#if this.transferAllowance}}
                <button type="button" class="wp-swap-stat" {{on "click" this.openTransferSection}}>
                  <strong>{{this.transferAllowance.remaining}} pts <span aria-hidden="true">›</span></strong>
                  <small>DISPONÍVEL P/ TRANSFERIR</small>
                </button>
              {{/if}}
              <button type="button" class="wp-swap-stat" {{on "click" this.toggleInfo}}>
                <strong>{{this.multiplierLabel}} <span aria-hidden="true">›</span></strong>
                <small>MULTIPLICADOR</small>
              </button>
              <button type="button" class="wp-swap-stat" {{on "click" this.toggleInfo}}>
                <strong>Tópico criado: +{{this.rules.points_per_topic}} pts</strong>
                <small>REGRAS DE PONTUAÇÃO</small>
              </button>
            </div>
          </div>

          <nav class="wp-wallet-actions" aria-label="Navegação de pontos">
            <button type="button" class={{concat "wp-wallet-action " this.transferTabClass}} aria-pressed={{this.isTransferSection}} data-section="transfer" {{on "click" this.selectSection}}>
              <span class="wp-wallet-action__icon">{{dIcon "paper-plane"}}</span>
              <span class="wp-wallet-action__label">Transferir</span>
            </button>
            <button type="button" class={{concat "wp-wallet-action " this.historyTabClass}} aria-pressed={{this.isHistorySection}} data-section="history" {{on "click" this.selectSection}}>
              <span class="wp-wallet-action__icon">{{dIcon "clock-rotate-left"}}</span>
              <span class="wp-wallet-action__label">Extrato</span>
            </button>
            <button type="button" class={{concat "wp-wallet-action " this.rewardsTabClass}} aria-pressed={{this.isRewardsSection}} data-section="rewards" {{on "click" this.selectSection}}>
              <span class="wp-wallet-action__icon">{{dIcon "gift"}}</span>
              <span class="wp-wallet-action__label">Benefícios</span>
            </button>
            <button type="button" class={{concat "wp-wallet-action " this.redemptionsTabClass}} aria-pressed={{this.isRedemptionsSection}} data-section="redemptions" {{on "click" this.selectSection}}>
              <span class="wp-wallet-action__icon">{{dIcon "coins"}}</span>
              <span class="wp-wallet-action__label">Minhas trocas</span>
            </button>
            {{#if this.showGames}}
              <button type="button" class={{concat "wp-wallet-action " this.gamesTabClass}} aria-pressed={{this.isGamesSection}} data-section="games" {{on "click" this.selectSection}}>
                <span class="wp-wallet-action__icon">{{dIcon "gamepad"}}</span>
                <span class="wp-wallet-action__label">Jogos</span>
              </button>
            {{/if}}
          </nav>
        </div>
      </header>

      {{#if this.hasSocialMissions}}
        <section class="wp-social-bonus" aria-label="Pontos extras">
          <div class="wp-social-bonus__head">
            <div>
              <h2>Pontos extras</h2>
              <p>Siga a Westan nas redes sociais e ganhe +{{this.socialBonusAmount}} pontos em cada plataforma (válido 1x por conta).</p>
            </div>
          </div>

          <div class="wp-social-bonus__grid">
            {{#each this.socialMissions key="id" as |mission|}}
              <div class={{if mission.claimed "wp-social-card is-claimed" "wp-social-card"}}>
                <div class={{concat "wp-social-card__icon is-" mission.id}} aria-hidden="true">
                  {{#if mission.isTwitter}}
                    <svg viewBox="0 0 24 24" fill="currentColor"><path d="M18.244 2.25h3.308l-7.227 8.26 8.502 11.24H16.17l-5.214-6.817L4.99 21.75H1.68l7.73-8.835L1.254 2.25H8.08l4.713 6.231zm-1.161 17.52h1.833L7.084 4.126H5.117z" /></svg>
                  {{else if mission.isInstagram}}
                    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect width="20" height="20" x="2" y="2" rx="5" ry="5" /><path d="M16 11.37A4 4 0 1 1 12.63 8 4 4 0 0 1 16 11.37z" /><line x1="17.5" x2="17.51" y1="6.5" y2="6.5" /></svg>
                  {{else if mission.isTiktok}}
                    <svg viewBox="0 0 24 24" fill="currentColor"><path d="M19.59 6.69a4.83 4.83 0 0 1-3.77-4.25V2h-3.45v13.67a2.89 2.89 0 0 1-5.2 1.74 2.89 2.89 0 0 1 2.31-4.64 2.93 2.93 0 0 1 .88.13V9.4a6.84 6.84 0 0 0-1-.05A6.33 6.33 0 0 0 5 20.1a6.34 6.34 0 0 0 10.86-4.43v-7a8.16 8.16 0 0 0 4.77 1.52v-3.4a4.85 4.85 0 0 1-1-.1Z" /></svg>
                  {{else if mission.isThreads}}
                    <svg viewBox="0 0 24 24" fill="currentColor"><path d="M12.186 24h-.007c-3.581-.024-6.334-1.205-8.184-3.509C2.35 18.44 1.5 15.586 1.472 12.01v-.017c.03-3.579.879-6.43 2.525-8.482C5.845 1.205 8.6.024 12.18 0h.014c2.746.02 5.043.725 6.826 2.098 1.677 1.29 2.858 3.13 3.509 5.467l-2.04.569c-1.104-3.96-3.898-5.984-8.304-6.015-2.91.022-5.11.936-6.54 2.717C4.307 6.504 3.616 8.914 3.589 12c.027 3.086.718 5.496 2.057 7.164 1.43 1.783 3.631 2.698 6.54 2.717 2.623-.02 4.358-.631 5.8-2.045 1.647-1.613 1.618-3.593 1.09-4.798-.31-.71-.873-1.3-1.634-1.75-.192 1.352-.622 2.446-1.284 3.272-.886 1.102-2.14 1.704-3.73 1.79-1.202.065-2.361-.218-3.259-.801-1.063-.689-1.685-1.74-1.752-2.964-.065-1.19.408-2.285 1.33-3.082.88-.76 2.119-1.207 3.583-1.291a13.853 13.853 0 0 1 3.02.142c-.126-.742-.375-1.332-.75-1.757-.513-.586-1.308-.883-2.359-.89h-.029c-.844 0-1.992.232-2.721 1.32l-1.757-1.18c.98-1.454 2.568-2.256 4.478-2.256h.044c3.194.02 5.097 1.975 5.287 5.388.108.046.216.094.321.142 1.49.7 2.58 1.761 3.154 3.07.797 1.82.871 4.79-1.548 7.158-1.85 1.81-4.094 2.628-7.277 2.65Zm1.003-11.69c-.242 0-.487.007-.739.021-1.836.103-2.98.946-2.916 2.143.067 1.256 1.452 1.839 2.784 1.767 1.224-.065 2.818-.543 3.086-3.71a10.5 10.5 0 0 0-2.215-.221Z" /></svg>
                  {{else}}
                    <svg viewBox="0 0 24 24" fill="currentColor"><path d="M12 10.8c-1.087-2.114-4.046-6.053-6.798-7.995C2.566.944 1.561 1.266.902 1.565.139 1.908 0 3.08 0 3.768c0 .69.378 5.65.624 6.479.815 2.736 3.713 3.66 6.383 3.364.136-.02.275-.039.415-.056-.138.022-.276.04-.415.056-3.912.58-7.387 2.005-2.83 7.078 5.013 5.19 6.87-1.113 7.823-4.308.953 3.195 2.05 9.271 7.733 4.308 4.267-4.308 1.172-6.498-2.74-7.078a8.741 8.741 0 0 1-.415-.056c.14.017.279.036.415.056 2.67.297 5.568-.628 6.383-3.364.246-.828.624-5.79.624-6.478 0-.69-.139-1.861-.902-2.206-.659-.298-1.664-.62-4.3 1.24C16.046 4.748 13.087 8.687 12 10.8Z" /></svg>
                  {{/if}}
                </div>
                <div class="wp-social-card__meta">
                  <strong>{{mission.label}}</strong>
                  <span>+{{mission.amount}} pts</span>
                </div>
                <button
                  type="button"
                  class="wp-social-card__btn"
                  data-platform={{mission.id}}
                  disabled={{mission.disabled}}
                  {{on "click" this.claimSocialMission}}
                >
                  {{#if mission.claimed}}
                    {{dIcon "check"}} Seguido
                  {{else if mission.isClaiming}}
                    Creditando…
                  {{else}}
                    Seguir
                  {{/if}}
                </button>
              </div>
            {{/each}}
          </div>

          {{#if this.socialFeedback}}
            <p class="wp-social-bonus__feedback" role="status">{{this.socialFeedback}}</p>
          {{/if}}
        </section>
      {{/if}}

      {{#if this.showInfo}}
        <dialog class="westan-points-info" aria-labelledby="wp-info-title" {{didInsert this.openInfoDialog}} {{on "close" this.closeInfo}} {{on "click" this.dismissInfoBackdrop}}>
          <button type="button" aria-label="Fechar" {{on "click" this.toggleInfo}}>{{dIcon "xmark"}}</button>
          <h2 id="wp-info-title">Como funciona</h2>
          <div class="westan-points-rules" aria-label="Regras de pontuação">
            <span><b>+{{this.rules.points_per_topic}}</b> por tópico criado</span>
            <span><b>{{this.rules.vip_multiplier}}x</b> para VIP elegível</span>
            <span><b>+{{this.socialBonusAmount}}</b> por rede social seguida</span>
            <span><b>Validade:</b> ciclo trimestral</span>
          </div>
          <p>Participe da comunidade criando novos tópicos para acumular pontos. Cada tópico criado rende {{this.rules.points_per_topic}} pontos (respostas em tópicos não pontuam). Somente membros VIP pagantes, incluídos no grupo elegível, recebem o multiplicador.</p>
          <p>Você também pode ganhar pontos extras seguindo os perfis oficiais da Westan no Twitter/X, Instagram, Bluesky, TikTok e Threads (+{{this.socialBonusAmount}} pontos em cada plataforma, válido uma única vez por conta).</p>
          <p>O VIP resgatado com pontos mantém os benefícios do grupo VIP durante o período da oferta, mas a pontuação continua em 1x.</p>
          <p>Os pontos são organizados em ciclos trimestrais. Por exemplo, tudo o que for conquistado em junho, julho e agosto pode ser usado até 30 de setembro; o saldo restante desse ciclo expira em 1º de outubro.</p>
          <p>Nas trocas, usamos primeiro os pontos do ciclo que vence antes. Assim, somente o saldo não utilizado de cada trimestre expira.</p>
          <p>Benefícios automáticos, como dias de VIP, são ativados na hora. Os demais ficam pendentes até a confirmação da equipe.</p>
          <p>Você também pode transferir pontos para outro membro. As transferências mantêm a validade original dos pontos e não recebem multiplicador VIP.</p>
          <p>Limite mensal de envio: 200 pontos para membros comuns e VIP; 400 pontos para Premium. O limite é renovado no dia 1, no fuso do servidor. Receber pontos não consome esse limite.</p>
        </dialog>
      {{/if}}

      {{#if this.isTransferSection}}
        <section class="westan-points-section westan-points-transfer">
          <div class="westan-points-section__heading"><div><small>Transferência</small><h2>Envie pontos</h2></div>{{dIcon "paper-plane"}}</div>
          {{#if this.isTransferForm}}
          <p>Compartilhe seus pontos com alguém da comunidade.</p>
          <form {{on "submit" this.submitTransfer}}>
            <fieldset disabled={{this.isBusy}}>
              <label for="wp-recipient">Para quem?</label>
              <div class="westan-points-recipient-picker">
                <input id="wp-recipient" role="combobox" aria-autocomplete="list" aria-expanded={{this.recipientSearchOpen}} aria-controls="wp-recipient-options" aria-activedescendant={{this.recipientActiveId}} required autocomplete="off" autocapitalize="none" spellcheck="false" placeholder="@nome ou primeiras letras" data-field="username" value={{this.transferDraft.username}} {{on "input" this.updateTransfer}} {{on "keydown" this.recipientKeydown}} {{on "blur" this.closeRecipientSearch}} />
                {{#if this.recipientSearchOpen}}
                  <ul id="wp-recipient-options" role="listbox" aria-label="Membros encontrados" class="westan-points-recipient-options">
                    {{#each this.recipientOptions as |member|}}
                      <li role="presentation"><button type="button" role="option" id={{member.optionId}} aria-selected={{member.highlighted}} tabindex="-1" data-username={{member.username}} {{on "mousedown" this.keepRecipientFocus}} {{on "click" this.selectRecipient}}>
                        {{#if member.avatar}}<img src={{member.avatar}} alt="" />{{/if}}
                        <span><strong>{{member.name}}</strong><small>@{{member.username}}</small></span>
                      </button></li>
                    {{/each}}
                  </ul>
                  {{#if this.recipientBusy}}<p role="status">Buscando membros…</p>{{/if}}
                  {{#if this.recipientError}}<p role="status">{{this.recipientError}}</p>{{/if}}
                {{/if}}
              </div>
              {{#if this.selectedRecipient}}<small class="westan-points-recipient-selected">{{dIcon "check"}} Destinatário: @{{this.selectedRecipient.username}}</small>{{/if}}
              <label for="wp-amount">Quantidade de pontos</label>
              <input id="wp-amount" required type="number" min="1" step="1" max={{this.maxTransferAmount}} inputmode="numeric" placeholder="0" data-field="amount" value={{this.transferDraft.amount}} {{on "input" this.updateTransfer}} />
              <small>Disponível: {{this.formattedBalance}} pontos</small>
              {{#if this.transferAllowance}}<p class="westan-points-transfer__notice" role="status">Limite mensal: <strong>{{this.transferAllowance.limit}} pontos</strong> · Enviados: {{this.transferAllowance.sent}} · Restam: <strong>{{this.transferAllowance.remaining}} pontos</strong>. Renovação no dia 1.</p>{{/if}}
              <label for="wp-description">Descrição <small>(opcional)</small></label>
              <textarea id="wp-description" maxlength="200" placeholder="Deixe uma mensagem…" data-field="description" value={{this.transferDraft.description}} {{on "input" this.updateTransfer}}></textarea>
              <p class="westan-points-transfer__notice">Os pontos enviados mantêm a data de expiração original.</p>
              <button class="westan-points-submit" type="submit" disabled={{this.isBusy}}>{{dIcon "paper-plane"}} Revisar transferência</button>
            </fieldset>
          </form>
          {{#if this.transferMessage}}<p class="westan-points-feedback" role="alert">{{this.transferMessage}}</p>{{/if}}
          {{else}}
            <div class="westan-points-transfer-stage" tabindex="-1" aria-label="Confirmação da transferência" {{didInsert this.focusTransferStage}}>
              {{#if this.isTransferSuccess}}
                <div class="westan-points-transfer-success">
                  <div class="westan-points-success-icon" aria-hidden="true">{{dIcon "check"}}</div>
                  <h3>Transferência confirmada</h3>
                  <p role="status">{{this.transferMessage}}</p>
                  <div class="westan-points-receipt-amount"><strong>{{this.reviewedTransfer.amount}}</strong><span>pontos transferidos</span></div>
                  <dl class="westan-points-receipt">
                    <div><dt>Para</dt><dd>{{this.reviewedTransfer.name}}<small>@{{this.reviewedTransfer.username}}</small></dd></div>
                    {{#if this.reviewedTransfer.description}}<div><dt>Descrição</dt><dd>{{this.reviewedTransfer.description}}</dd></div>{{/if}}
                    {{#if this.transferReceiptDate}}<div><dt>Data e hora</dt><dd>{{this.transferReceiptDate}}</dd></div>{{/if}}
                    {{#if this.transferReceipt.id}}<div><dt>Comprovante</dt><dd>#{{this.transferReceipt.id}}</dd></div>{{/if}}
                    <div><dt>Saldo restante</dt><dd>{{this.formattedBalance}} pontos</dd></div>
                  </dl>
                  {{#if this.transferRefreshWarning}}<p role="status">{{this.transferRefreshWarning}}</p>{{/if}}
                  <button type="button" class="westan-points-submit" disabled={{this.isBusy}} {{on "click" this.newTransfer}}>Fazer outra transferência</button>
                </div>
              {{else}}
                <h3>{{if this.isTransferError "Não foi possível confirmar a transferência" "Confira antes de confirmar"}}</h3>
                <div class="westan-points-transfer-recipient">
                  {{#if this.reviewedTransfer.avatar}}<img src={{this.reviewedTransfer.avatar}} alt="" />{{/if}}
                  <div><strong>{{this.reviewedTransfer.name}}</strong><small>@{{this.reviewedTransfer.username}}</small></div>
                </div>
                <dl>
                  <div><dt>Quantidade</dt><dd>{{this.reviewedTransfer.amount}} pontos</dd></div>
                  {{#if this.reviewedTransfer.description}}<div><dt>Descrição</dt><dd>{{this.reviewedTransfer.description}}</dd></div>{{/if}}
                </dl>
                <p class="westan-points-transfer__notice">Os pontos serão descontados do seu saldo e manterão a validade original.</p>
                {{#if this.transferMessage}}<p class="westan-points-feedback" role="alert">{{this.transferMessage}}</p>{{/if}}
                <div class="westan-points-transfer-actions">
                  <button type="button" class="westan-points-submit" disabled={{this.isBusy}} {{on "click" this.confirmTransfer}}>{{if this.isBusy "Confirmando…" (if this.isTransferError "Tentar novamente" "Confirmar transferência")}}</button>
                  {{#unless this.transferUncertain}}<button type="button" class="westan-points-cancel" disabled={{this.isBusy}} {{on "click" this.cancelTransfer}}>{{if this.isTransferError "Voltar e corrigir" "Cancelar"}}</button>{{/unless}}
                </div>
              {{/if}}
            </div>
          {{/if}}
        </section>
      {{/if}}

      {{#if this.isRewardsSection}}
        <section class="westan-points-section">
          <div class="westan-points-section__heading">
            <div><small>CATÁLOGO</small><h2>Troque seus pontos</h2></div>
            <span>{{this.wallet.lifetime_earned}} acumulados</span>
          </div>
          <div class="westan-reward-grid">
            {{#each this.rewardRows as |reward|}}
              <article class="westan-reward-card">
                <div class="westan-reward-card__visual">
                  {{#if reward.image_url}}
                    <img src={{reward.image_url}} alt="" />
                  {{else}}
                    {{dIcon "gift"}}
                  {{/if}}
                </div>
                <div class="westan-reward-card__content">
                  <small>{{reward.stock_label}}</small>
                  <h3>{{reward.title}}</h3>
                  <p>{{reward.description}}</p>
                  <div class="westan-reward-card__footer">
                    <strong>{{reward.cost}} <span>pontos</span></strong>
                    <button type="button" data-reward-id={{reward.id}} disabled={{reward.disabled}} {{on "click" this.redeem}}>Trocar</button>
                  </div>
                </div>
              </article>
            {{else}}
              <div class="westan-points-empty">Nenhum benefício disponível ainda.</div>
            {{/each}}
          </div>
        </section>
      {{/if}}

      {{#if this.isHistorySection}}
        <section class="westan-points-section">
          <div class="westan-points-section__heading"><div><h2>Movimentações</h2></div>{{dIcon "clock-rotate-left"}}</div>
          <div class="westan-points-filters-bar">
            <div class="westan-points-filters" aria-label="Filtrar movimentações" {{didInsert this.setupFilterPill}}>
              {{#each this.historyFilters as |filter|}}<button type="button" class={{if filter.selected "is-active"}} aria-pressed={{if filter.selected "true" "false"}} data-filter={{filter.id}} {{on "click" this.changeHistoryFilter}}>{{filter.label}}</button>{{/each}}
            </div>
            {{#if this.searchQuery}}
              <button type="button" class="wp-clear-search-pill" {{on "click" this.clearSearch}}>Filtro: “{{this.searchQuery}}” ×</button>
            {{/if}}
          </div>
          <div class="westan-points-list" aria-busy={{this.historyBusy}}>
            {{#each this.filteredTransactions as |item|}}
              <article class={{concat "westan-points-list__row " item.amount_class}}>
                <span>{{dIcon item.icon}}</span>
                <div><strong>{{item.description}}</strong><small>{{item.origin_label}} · {{item.date_label}}</small>{{#if item.note}}<p>{{item.note}}</p>{{/if}}{{#if item.reversed}}<small>Anulado</small>{{/if}}</div>
                <b>{{item.amount_label}}<small>pontos</small></b>
              </article>
            {{else}}
              <div class="westan-points-empty">{{if this.searchQuery "Nenhuma movimentação encontrada para essa busca." "Seu histórico aparecerá aqui."}}</div>
            {{/each}}
          </div>
          {{#if this.data.next_cursor}}<button class="westan-points-load-more" type="button" disabled={{this.historyBusy}} {{on "click" this.loadMoreHistory}}>{{if this.historyBusy "Carregando…" "Ver mais movimentações"}}</button>{{/if}}
        </section>
      {{/if}}

      {{#if this.isRedemptionsSection}}
        <section class="westan-points-section">
          <div class="westan-points-section__heading"><div><small>SOLICITAÇÕES</small><h2>Minhas trocas</h2></div></div>
          <div class="westan-points-list">
            {{#each this.redemptions as |item|}}
              <article class="westan-redemption-row">
                <div><strong>{{item.reward.title}}</strong><small>{{item.detail_label}}</small></div>
                <span class={{item.status_class}}>{{item.status_label}}</span>
              </article>
            {{else}}
              <div class="westan-points-empty">Você ainda não realizou trocas.</div>
            {{/each}}
          </div>
        </section>
      {{/if}}

      {{#if this.isGamesSection}}
        <section class="westan-points-section wp-games">
          <div class="westan-points-section__heading">
            <div><h2>Seus pontos nos jogos</h2></div>
            {{#if this.data.games.can_play}}<a class="wp-games__play" href="/jogos">Jogar</a>{{/if}}
          </div>

          <dl class="wp-games__totals">
            <div class="wp-games__total">
              <dt>Ganhou</dt>
              <dd class="is-positive">{{this.gamesSummary.won_label}}</dd>
              <dd class="wp-games__hint">em prêmios</dd>
            </div>
            <div class="wp-games__total">
              <dt>Perdeu</dt>
              <dd class="is-negative">{{this.gamesSummary.lost_label}}</dd>
              <dd class="wp-games__hint">em {{this.gamesSummary.plays_label}}</dd>
            </div>
            <div class="wp-games__total is-net">
              <dt>Resultado</dt>
              <dd class={{this.gamesSummary.net_class}}>{{this.gamesSummary.net_label}}</dd>
              <dd class="wp-games__hint">ganhou menos perdeu</dd>
            </div>
          </dl>

          <div class="westan-points-list">
            {{#each this.gameRows as |game|}}
              <article class={{concat "westan-points-list__row wp-games__row " game.net_class}}>
                <span>{{dIcon "gamepad"}}</span>
                <div><strong>{{game.name}}</strong><small>{{game.plays_label}} · ganhou {{game.won}} · perdeu {{game.lost}}</small></div>
                <b>{{game.net_label}}<small>pontos</small></b>
              </article>
            {{else}}
              <div class="westan-points-empty">Você ainda não jogou. Seus ganhos e perdas aparecerão aqui.</div>
            {{/each}}
          </div>
        </section>
      {{/if}}

      {{/if}}

      {{#if this.isConfigPage}}
        <section class="westan-points-admin">
          <div class="westan-points-section__heading"><div><small>ADMINISTRAÇÃO</small><h2>Gerenciar benefícios</h2></div></div>

          {{#if this.adminMessage}}<p role="status" class="westan-points-feedback">{{this.adminMessage}}</p>{{/if}}
          <form class="westan-points-admin__form" {{on "submit" this.createReward}}>
            <label>Título<input required value={{this.rewardDraft.title}} data-field="title" {{on "input" this.updateRewardDraft}} /></label>
            <label>Custo em pontos<input required type="number" min="1" value={{this.rewardDraft.cost}} data-field="cost" {{on "input" this.updateRewardDraft}} /></label>
            <label>Tipo de benefício
              <select data-field="reward_type" {{on "change" this.updateRewardDraft}}>
                <option value="manual" selected={{this.isManualRewardDraft}}>Entrega manual</option>
                <option value="vip_group_access" selected={{this.isVipRewardDraft}}>Acesso temporário ao grupo VIP</option>
              </select>
            </label>
            {{#if this.isVipRewardDraft}}
              <label>Duração do VIP em dias<input required type="number" min="1" max="3650" value={{this.rewardDraft.duration_days}} data-field="duration_days" {{on "input" this.updateRewardDraft}} /></label>
            {{/if}}
            <label>Estoque <small>(vazio = ilimitado)</small><input type="number" min="0" value={{this.rewardDraft.stock}} data-field="stock" {{on "input" this.updateRewardDraft}} /></label>
            <label>URL da imagem<input value={{this.rewardDraft.image_url}} data-field="image_url" {{on "input" this.updateRewardDraft}} /></label>
            <label class="is-wide">Descrição<textarea value={{this.rewardDraft.description}} data-field="description" {{on "input" this.updateRewardDraft}}></textarea></label>
            <label class="is-wide">Instruções internas<textarea value={{this.rewardDraft.fulfillment_instructions}} data-field="fulfillment_instructions" {{on "input" this.updateRewardDraft}}></textarea></label>
            <div class="westan-points-admin__form-actions">
              <button type="submit" disabled={{this.isBusy}}>{{dIcon "plus"}} {{this.rewardSubmitLabel}}</button>
              {{#if this.editingRewardId}}
                <button type="button" {{on "click" this.cancelRewardEdit}}>Cancelar</button>
              {{/if}}
            </div>
          </form>

          <div class="westan-points-admin__catalog">
            {{#each this.adminRewards as |reward|}}
              <article>
                <div><strong>{{reward.title}}</strong><small>{{reward.cost}} pontos{{#if reward.automatic_fulfillment}} · VIP por {{reward.duration_days}} dias{{/if}}</small></div>
                <button type="button" data-reward-id={{reward.id}} {{on "click" this.editReward}}>Editar</button>
                <button type="button" data-reward-id={{reward.id}} {{on "click" this.toggleReward}}>{{if reward.enabled "Desativar" "Ativar"}}</button>
              </article>
            {{/each}}
          </div>

          <div class="westan-points-section__heading"><div><small>FILA</small><h2>Solicitações de troca</h2></div></div>
          <div class="westan-points-admin__redemptions">
            {{#each this.adminRedemptions as |item|}}
              <article>
                <div><strong>{{item.user.display_name}} · {{item.reward.title}}</strong><small>@{{item.user.username}} · {{item.cost}} pontos · {{item.date_label}}</small></div>
                <span class={{item.status_class}}>{{item.status_label}}</span>
                {{#if item.is_pending}}
                  <button type="button" data-redemption-id={{item.id}} data-status="approved" {{on "click" this.setRedemptionStatus}}>Aprovar</button>
                  <button type="button" data-redemption-id={{item.id}} data-status="rejected" {{on "click" this.setRedemptionStatus}}>Recusar</button>
                {{/if}}
                {{#if item.is_approved}}
                  <button type="button" data-redemption-id={{item.id}} data-status="fulfilled" {{on "click" this.setRedemptionStatus}}>Marcar como entregue</button>
                {{/if}}
              </article>
            {{/each}}
          </div>

          <form class="westan-points-admin__adjustment" {{on "submit" this.submitAdjustment}}>
            <h3>Ajuste manual</h3>
            <input required placeholder="Username" value={{this.adjustment.username}} data-field="username" {{on "input" this.updateAdjustment}} />
            <input required type="number" placeholder="Pontos (+ ou -)" value={{this.adjustment.amount}} data-field="amount" {{on "input" this.updateAdjustment}} />
            <input placeholder="Motivo" value={{this.adjustment.description}} data-field="description" {{on "input" this.updateAdjustment}} />
            <button type="submit" disabled={{this.isBusy}}>Aplicar ajuste</button>
          </form>
        </section>
      {{/if}}
    </main>
  </template>
}
