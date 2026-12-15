    const weeklyCoverage = all('[data-weekly-coverage]');
    const setRankingFeedback = message => {
      rankings.forEach(({notes, kind}) => {
        const state = notes.find(node => node.hasAttribute('data-' + kind + '-state'));
        if (state) { state.hidden = false; state.textContent = message; }
      });
    };
    const updateRanking = (view, ranking, agents = []) => {
      const {root, rows: rankingRows, empty, records, kind, notes} = view;
      if (!root || !rankingRows) return;
      const daily = kind === 'weekly' && ranking?.source === 'daily';
      const elapsed = ranking?.elapsed_days;
      const validElapsed = Number.isInteger(elapsed) && elapsed >= 1 && elapsed <= 7;
      const validDays = days => validElapsed && Number.isInteger(days) && days >= 0 && days <= elapsed;
      if (kind === 'weekly') {
        const coverage = (name, days, available) => name + ': ' + (available === false ? 'немає даних' :
          validDays(days) ? days + '/' + elapsed : 'покриття невідоме');
        setText(weeklyCoverage, daily && ranking.available && Array.isArray(ranking.entries) ? 'Дні з даними · ' +
          coverage('Codex', ranking.observed_days, ranking.codex_available) + ' · ' +
          coverage('Claude', ranking.claude_observed_days, ranking.claude_available) : '');
      }
      if (!ranking || !Array.isArray(ranking.entries) || (kind === 'weekly' && ranking.source === 'daily' && ranking.available !== true)) {
        text(`[data-${kind}-state]`, kind === 'weekly' && ranking?.source === 'daily' ? 'Ще немає статистики за цей тиждень' : 'Статистика поки недоступна', root);
        text(`[data-${kind}-pending]`, '', root);
        if (empty) { empty.hidden = false; empty.textContent = 'Немає доступних даних рейтингу'; }
        if (rankingRows.children.length) rankingRows.replaceChildren();
        records.clear();
        notes.forEach(node => {
          if (!node.classList.contains('ranking-note')) node.classList.add('ranking-note');
          node.hidden = !node.textContent;
        });
        return;
      }
      const seen = new Set();
      const split = kind === 'weekly';
      const validTokens = value => Number.isSafeInteger(value) && value >= 0;
      const entries = ranking.entries.filter(row => row && /^[0-9a-f]{8}$/i.test(row.id) &&
        (validTokens(row.tokens) || (split && validTokens(row.claude_tokens))) && /^#[0-9a-f]{6}$/i.test(row.color))
        .filter(row => {
          const id = row.id.toUpperCase();
          if (seen.has(id) || id === '00000000') return false;
          seen.add(id); return true;
        }).slice(0, split ? 24 : 12).sort((a, b) => {
          const aCodex = validTokens(a.tokens), bCodex = validTokens(b.tokens);
          if (aCodex !== bCodex) return aCodex ? -1 : 1;
          const difference = aCodex ? b.tokens - a.tokens : b.claude_tokens - a.claude_tokens;
          return difference || a.id.localeCompare(b.id);
        });
      const total = entries.reduce((sum, row) => sum + (validTokens(row.tokens) ? BigInt(row.tokens) : 0n), 0n);
      const retained = new Set();
      const rows = entries.map((row, index) => {
        const id = row.id.toUpperCase();
        retained.add(id);
        let record = records.get(id);
        if (!record) {
          const tr = document.createElement('tr');
          const cells = Array.from({length: split ? 5 : 4}, () => tr.appendChild(document.createElement('td')));
          const color = document.createElement('span');
          color.className = 'weekly-agent-color'; color.setAttribute('aria-hidden', 'true');
          record = {tr, cells, color, values: []};
          records.set(id, record);
        }
        const hasCodex = validTokens(row.tokens);
        const values = [hasCodex ? String(index + 1) : '—', typeof row.name === 'string' ? row.name : row.id,
          hasCodex ? number(row.tokens) : '—'];
        if (split) values.push(validTokens(row.claude_tokens) ? number(row.claude_tokens) : '—');
        const share = !hasCodex ? '—' : row.tokens > 0 && BigInt(row.tokens) * 1000n < total ? '<0,1%' :
          `${decimal.format(total ? Number((BigInt(row.tokens) * 1000n + total / 2n) / total) / 10 : 0)}%`;
        values.push(share);
        const partial = [];
        if (daily && validElapsed) {
          for (const [provider, available, days] of [
            ['Codex', ranking.codex_available, row.codex_observed_days ?? row.observed_days],
            ['Claude', ranking.claude_available, row.claude_observed_days],
          ]) {
            if (available === false || days === elapsed) continue;
            partial.push(provider + ': ' + (validDays(days) ? days + '/' + elapsed + ' дн.' : 'покриття невідоме'));
          }
        }
        const coverage = partial.join(' · ');
        values.forEach((value, column) => {
          if (record.values[column] === value && (column !== 1 || record.coverage === coverage)) return;
          const td = record.cells[column];
          td.textContent = value;
          if (column === 1) {
            td.prepend(record.color);
            if (coverage) {
              const detail = document.createElement('small');
              detail.className = 'agent-coverage';
              detail.textContent = coverage;
              td.append(detail);
            }
            record.coverage = coverage;
          }
        });
        record.values = values;
        if (record.rgb !== row.color) { record.color.style.backgroundColor = row.color; record.rgb = row.color; }
        return record.tr;
      });
      for (const id of records.keys()) if (!retained.has(id)) records.delete(id);
      if (rankingRows.children.length !== rows.length || rows.some((row, index) => rankingRows.children[index] !== row))
        rankingRows.replaceChildren(...rows);
      if (empty) {
        empty.hidden = entries.length > 0;
        const label = kind === 'lifetime' ? 'Ще немає статистики токенів' : 'За цей тиждень ще немає статистики токенів';
        if (empty.textContent !== label) empty.textContent = label;
      }
      const known = new Set(entries.map(row => row.id.toUpperCase()));
      const pending = Array.isArray(agents) ? agents.filter(agent => agent && agent.online &&
        typeof agent.id === 'string' && !known.has(agent.id.toUpperCase())).slice(0, 12) : [];
      text(`[data-${kind}-pending]`, pending.length ? `Ще немає статистики: ${pending.map(agent =>
        typeof agent.name === 'string' ? agent.name : agent.id).join(', ')}` : '', root);
      const week = String(ranking.week);
      if (kind === 'weekly') text('[data-weekly-period]', /^\d{8}$/.test(week) ?
        `${week.slice(6, 8)}.${week.slice(4, 6)}.${week.slice(0, 4)} · понеділок–неділя, Київ` : 'Очікування синхронізації часу', root);
      const incomplete = daily && (typeof ranking.coverage_complete === 'boolean' ? !ranking.coverage_complete :
        ranking.codex_available === false || ranking.claude_available === false || !validElapsed ||
        [ranking.observed_days, ranking.claude_observed_days].some(days => validDays(days) && days < elapsed) ||
        entries.some(row => [row.codex_observed_days ?? row.observed_days, row.claude_observed_days]
          .some(days => validDays(days) && days < elapsed)));
      text(`[data-${kind}-state]`, ranking.save_failed === true ? 'Не вдалося зберегти статистику. Показано поточні дані.' : incomplete ? 'Статистика за тиждень поки неповна' : '', root);
      notes.forEach(node => {
        if (!node.classList.contains('ranking-note')) node.classList.add('ranking-note');
        node.hidden = !node.textContent;
      });

    };
    const duration = milliseconds => {
      if (!finite(milliseconds) || milliseconds < 0) return missing;
      const seconds = Math.floor(milliseconds / 1000);
      const days = Math.floor(seconds / 86400);
      const hours = Math.floor(seconds / 3600) % 24;
      const minutes = Math.floor(seconds / 60) % 60;
      return `${days ? `${days} д ` : ''}${hours} год ${minutes} хв`;
    };
    const quotaClock = new Intl.DateTimeFormat('uk-UA', {hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Kyiv'});
    const weeklyQuotaClock = new Intl.DateTimeFormat('uk-UA', {
      day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', timeZone: 'Europe/Kyiv'
    });
    const firmwareDate = new Intl.DateTimeFormat('uk-UA', {dateStyle: 'medium', timeStyle: 'short'});
    const firmwareDateNodes = all('[data-firmware-date]');
    const rotationStatusNodes = all('[data-quota-rotation-status]');
    const otaProgress = one('#ota-progress');
    const appearanceForms = all('form[action="/sky-colors"]');
    const quotaMissing = all('[data-quota-missing]');
    const snapshotNotices = all('[data-snapshot-notice]');
    const quotaGuidance = all('[data-quota-guidance]');
    const quotaResetRows = new Map(['codex', 'claude'].map(provider =>
      [provider, all(`[data-quota-reset-row="${provider}"]`)]));
    const quotaCards = new Map(all('[data-quota-card]').map(card => [card.dataset.quotaCard, {
      card, meter: one('[data-quota-meter]', card), current: one('[data-quota-current]', card),
      meta: one(`[data-live="${card.dataset.quotaCard}-quota-meta"]`, card), empty: one('[data-quota-empty]', card),
    }]));
    const compactSeconds = seconds => seconds < 60 ? `${Math.floor(seconds)} ${portalStrings.seconds}` :
      seconds < 3600 ? `${Math.floor(seconds / 60)} ${portalStrings.minutes}` : `${Math.floor(seconds / 3600)} ${portalStrings.hours}`;
    const snapshotTime = new Intl.DateTimeFormat('uk-UA', {
      dateStyle: 'short', timeStyle: 'medium', timeZone: 'Europe/Kyiv',
    });
    const loadedAt = snapshotTime.format(new Date());
    let lastSnapshot = '';
    const markSnapshotStale = () => {
      const age = lastSnapshot ? 'Останні дані за ' + lastSnapshot + ' (Київ).' : 'Дані зі сторінки, завантаженої ' + loadedAt + ' (Київ).';
      snapshotNotices.forEach(node => { node.hidden = false; node.textContent = age; });
      quotaCards.forEach(({card, current, meta}) => {
        card.dataset.active = 'false';
        card.dataset.stale = 'true';
        if (current) current.hidden = true;
        if (meta) { meta.removeAttribute('title'); meta.textContent = 'Застарілі дані'; }
      });
      for (const key of ['wifi', 'agents', 'activity', 'rssi', 'matrix', 'clock']) live(key, missing);
      all(agentSelector).forEach(row => {
        agentStates.delete(row);
        text('[data-agent-state],[data-agent-activity]', 'Невідомо', row);
        all('.agent-status', row).forEach(node => node.classList.toggle('online', false));
      });
    };
    const update = (status, sequence) => {
      reconcileSubmissions(status, sequence);
      const stamp = {uptime: status.uptime_ms, frames: status.frames, device: status.device_id, version: status.version};
      let fps = 'Очікування заміру';
      if (status.maintenance === true) fps = 'Обслуговування';
      else if (status.on === false) fps = 'Матриця вимкнена';
      else if (baseline && stamp.device === baseline.device && stamp.version === baseline.version && stamp.uptime > baseline.uptime && stamp.frames >= baseline.frames) {
        fps = `${decimal.format((stamp.frames - baseline.frames) * 1000 / (stamp.uptime - baseline.uptime))} кадр/с`;
      }
      baseline = status.on === false || status.maintenance === true ? null : stamp;
      // New firmware supplies actual build time in UTC seconds. Version IDs are
      // manually advanced; interpret them as milliseconds only for legacy status.
      const legacyVersion = typeof status.version === 'string' && /^\d{13}$/.test(status.version) ? Number(status.version) : NaN;
      const buildMilliseconds = status.build_epoch === undefined ? legacyVersion :
        Number.isSafeInteger(status.build_epoch) && status.build_epoch >= 1700000000 && status.build_epoch <= 8640000000000
          ? status.build_epoch * 1000 : NaN;
      setText(firmwareDateNodes, Number.isSafeInteger(buildMilliseconds) && buildMilliseconds >= 1700000000000 && buildMilliseconds <= 8640000000000000
        ? firmwareDate.format(new Date(buildMilliseconds)) : missing);
      live('remaining', status.quota_known === true ?
        `${percent(status.remaining)}${status.quota_fresh === true ? '' : ` · ${portalStrings.remainingLastData}`}` : missing);
      live('quota-provider', status.quota_provider === 'claude' ? 'Claude Code · тиждень' : 'Codex');
      if (Number.isInteger(status.quota_rotation_minutes) && status.quota_rotation_minutes >= 1 && status.quota_rotation_minutes <= 60)
        rotationInputs.forEach(input => {
          if (!dirtyForms.has(input.closest('form'))) input.value = String(status.quota_rotation_minutes);
        });
      const rotationMinutes = Number.isInteger(status.quota_rotation_minutes) && status.quota_rotation_minutes >= 1 && status.quota_rotation_minutes <= 60
        ? status.quota_rotation_minutes : null;
      setText(rotationStatusNodes, rotationMinutes === null ? 'Інтервал чергування ще невідомий' :
        `Небо чергує сервіси кожні ${rotationMinutes} хв`);
      appearanceForms.forEach(form => {
        if (dirtyForms.has(form)) return;
        for (const provider of ['codex', 'claude']) {
          const color = status.sky_colors?.[provider];
          const input = one(`input[name=${provider}]`, form);
          if (input && typeof color === 'string' && /^#[0-9a-f]{6}$/i.test(color)) input.value = color.toLowerCase();
        }
      });
      for (const provider of ['codex', 'claude']) {
        const quota = status.quotas?.[provider];
        const known = quota?.known === true && finite(quota.remaining) && quota.remaining >= 0 && quota.remaining <= 100;
        const view = quotaCards.get(provider);
        live(`${provider}-remaining`, known ? `${percent(quota.remaining)}${!view && quota.fresh !== true ? ` · ${portalStrings.remainingLastData}` : ''}` : view ? '—' : missing);
        if (view) {
          const current = known && status.on === true && status.quota_available === true && status.quota_provider === provider;
          view.card.dataset.known = String(known);
          view.card.dataset.quotaLevel = !known ? '' : quota.remaining <= 5 ? 'critical' : quota.remaining < 20 ? 'low' : 'normal';
          view.card.dataset.active = String(current);
          view.card.dataset.stale = String(known && (quota.stale === true || quota.fresh === false));
          if (view.current) view.current.hidden = !current;
          if (view.meter) { view.meter.hidden = !known; view.meter.max = 100; view.meter.value = known ? quota.remaining : 0; }
          if (view.meta) view.meta.hidden = !known;
          if (view.empty) view.empty.hidden = known;
          const color = status.sky_colors?.[provider];
          if (typeof color === 'string' && /^#[0-9a-f]{6}$/i.test(color)) view.card.style.setProperty('--quota-color', color);
        }
      }
      const missingProviders = ['codex', 'claude'].filter(provider => {
        const quota = status.quotas?.[provider];
        return !(quota?.known === true && finite(quota.remaining) && quota.remaining >= 0 && quota.remaining <= 100);
      }).map(provider => provider === 'codex' ? 'Codex' : 'Claude Code');
      setText(quotaMissing, missingProviders.length ? 'Немає даних про ліміт ' + missingProviders.join(' і ') + '.' : '');
      quotaGuidance.forEach(node => { node.hidden = !missingProviders.length; });
      live('activity', percent(status.activity));
      live('agents', number(status.agents_count));
      live('wifi', status.wifi === true ? 'Підключено' : status.wifi === false ? 'Не підключено' : missing);
      live('fps', fps);
      live('uptime', duration(status.uptime_ms));
      live('heap', finite(status.heap) ? `${integer.format(status.heap / 1024)} КіБ` : missing);
      live('rssi', status.wifi === true && finite(status.rssi) && status.rssi !== -127 ? `${status.rssi} дБм` : missing);
      live('ota', typeof status.ota_label === 'string' ? status.ota_label : typeof status.ota === 'string' ? status.ota : missing);
      live('matrix', typeof status.matrix === 'string' ? status.matrix : missing);
      const outputLimit = status.output_limit_percent;
      live('output-limit', Number.isInteger(outputLimit) && outputLimit >= 0 && outputLimit < 100
        ? `Обмеження живлення активне · ${outputLimit}% від заданого рівня` : '');
      live('clock', controllerClock(status.time_epoch));
      live('updated', clock.format(new Date()));
      for (const provider of ['codex', 'claude']) {
        const quota = status.quotas?.[provider];
        if (quota?.known !== true || !finite(quota.remaining) || quota.remaining < 0 || quota.remaining > 100) {
          live(`${provider}-quota-meta`, '');
          live(`${provider}-quota-reset`, '');
          quotaCards.get(provider)?.meta?.removeAttribute('title');
          quotaResetRows.get(provider).forEach(node => { node.hidden = true; });
          continue;
        }
        const validReset = finite(quota?.reset_at) && quota.reset_at > 0 && quota.reset_at <= 8640000000000;
        const localReset = validReset ? (provider === 'claude' ? weeklyQuotaClock : quotaClock).format(new Date(quota.reset_at * 1000)) : '';
        const reset = validReset ? `${provider === 'codex' ? 'Скидання ліміту о ' : portalStrings.resetPrefix}${localReset}` : '';
        const validAge = finite(quota.age_seconds) && quota.age_seconds >= 0;
        const shortAge = validAge ? quota.age_seconds < 5 ? 'щойно' : `${compactSeconds(quota.age_seconds)}${portalStrings.ageSuffix}` : '';
        const age = validAge ? `${portalStrings.agePrefix}${shortAge}` : portalStrings.ageUnknown;
        const resetRows = quotaResetRows.get(provider);
        resetRows.forEach(node => { node.hidden = !validReset; });
        live(`${provider}-quota-reset`, reset);
        const stale = quota.stale === true || quota.fresh === false ? portalStrings.stale : '';
        const meta = quotaCards.get(provider)?.meta;
        if (!meta) {
          live(`${provider}-quota-meta`, [resetRows.length ? '' : reset, age, stale].filter(Boolean).join(' · '));
          continue;
        }
        let countdown = validReset ? `↻ ${provider === 'codex' ? 'о ' : ''}${localReset}` : '';
        if (validReset && finite(status.time_epoch) && status.time_epoch >= 1700000000 && status.time_epoch <= 8640000000000) {
          const minutes = Math.ceil((quota.reset_at - status.time_epoch) / 60);
          if (minutes >= 1440) countdown = `↻ через ${Math.floor(minutes / 1440)} д ${Math.floor(minutes / 60) % 24} год`;
          else countdown = minutes > 0 ? `↻ через ${Math.floor(minutes / 60)}:${String(minutes % 60).padStart(2, '0')}` : '↻ очікується';
        }
        meta.setAttribute('title', [reset, age, stale].filter(Boolean).join(' · '));
        live(`${provider}-quota-meta`, [countdown, countdown || !validAge ? shortAge : age, stale].filter(Boolean).join(' · '));
      }
      const compared = status.ota_checked_at;
      const checkedAt = Number.isSafeInteger(compared) && compared >= 1700000000 && compared <= 253402300799
        ? new Date(compared * 1000).toISOString().slice(0, 19).replace('T', ' ') + ' UTC' : 'Час невідомий';
      live('ota-last-compared', checkedAt);
      const progress = otaProgress;
      if (progress) {
        const valid = finite(status.ota_total) && status.ota_total > 0 && finite(status.ota_done);
        progress.hidden = !valid;
        if (valid) { progress.max = status.ota_total; progress.value = Math.max(0, Math.min(status.ota_done, status.ota_total)); }
      }
      if (['auto', 'on', 'off'].includes(status.power)) {
        all('.power button[name=mode]').forEach(button => button.setAttribute('aria-pressed', String(button.value === status.power)));
      }
      const range = one('#brightness');
      if (range && !dirtyForms.has(range.closest('form')) && Number.isInteger(status.brightness) && status.brightness >= 0 && status.brightness <= 255) {
        range.value = String(status.brightness);
        text('#brightnessValue', brightnessPercent(status.brightness));
      }
      const memorial = status.memorial;
      const blackHole = status.black_hole;
      if (blackHole && typeof blackHole.manual === 'boolean' &&
          Number.isInteger(blackHole.remaining_seconds) && blackHole.remaining_seconds >= 0 && blackHole.remaining_seconds <= 60) {
        text('[data-black-hole-state]', blackHole.manual ? `Відтворення · ${blackHole.remaining_seconds} с` : '');
        all('[data-black-hole-play]').forEach(button => {
          button.disabled = blackHole.can_play !== true || status.on !== true || status.maintenance === true || memorial?.active === true;
        });
        all('[data-black-hole-stop]').forEach(button => {
          button.disabled = !blackHole.manual || status.maintenance === true;
          button.hidden = !blackHole.manual;
        });
      }
      all('[data-buzzer-test]').forEach(button => { button.disabled = status.buzzer_ready !== true || status.maintenance === true; });
      const volumeForm = one('#buzzer-volume-form');
      if (volumeForm && Number.isInteger(status.buzzer_volume) && status.buzzer_volume >= 0 && status.buzzer_volume <= 100) {
        const volume = one('#buzzer-volume', volumeForm);
        if (volume && !dirtyForms.has(volumeForm)) {
          volume.value = String(status.buzzer_volume);
          text('#buzzer-volume-value', `${status.buzzer_volume}%`);
        }
        const controls = one('fieldset', volumeForm);
        if (controls) controls.disabled = status.buzzer_ready !== true || status.maintenance === true;
        all('button[type=submit],button:not([type])', volumeForm).forEach(button => {
          button.disabled = status.buzzer_ready !== true || status.maintenance === true;
        });
        text('[data-buzzer-save]', status.buzzer_save_failed === true ? 'Не вдалося зберегти гучність. Повторюємо спробу.' :
          status.buzzer_saving === true ? 'Збереження…' : '');
      }
      const light = status.external_light;
      setLightOutputs(light);
      const lightForm = one('#external-light-form');
      if (lightForm && light && ['first', 'second'].every(key => Number.isInteger(light[key]) && light[key] >= 0 && light[key] <= 100) &&
          ['ready', 'allowed', 'follow_matrix', 'saving', 'save_failed'].every(key => typeof light[key] === 'boolean')) {
        if (!dirtyForms.has(lightForm)) {
          for (const key of ['first', 'second']) {
            const input = one(`#light-${key}`, lightForm);
            if (input) input.value = String(light[key]);
            text(`#light-${key}-value`, `${light[key]}%`);
          }
          const follow = one('input[name=follow_matrix]', lightForm);
          if (follow) follow.checked = light.follow_matrix;
        }
        const controls = one('fieldset', lightForm);
        if (controls) controls.disabled = !light.ready || status.maintenance === true;
        text('[data-light-state]', !light.ready ? 'Помилка виходів. Підсвітку вимкнено.' :
          !light.allowed && (light.first || light.second) ? 'Вимкнено разом із матрицею або на час обслуговування.' :
          light.first || light.second ? portalStrings.on : portalStrings.off);
        text('[data-light-save]', light.save_failed ? 'Не вдалося зберегти. Повторюємо спробу.' : light.saving ? 'Збереження…' : '');
      }
      if (memorial && typeof memorial === 'object' && !Array.isArray(memorial) &&
          ['enabled', 'active', 'manual', 'time_ready', 'saving', 'save_failed'].every(key => typeof memorial[key] === 'boolean') &&
          Number.isInteger(memorial.remaining_seconds) && memorial.remaining_seconds >= 0 && memorial.remaining_seconds <= 60) {
        const checkbox = memorialForm && one('input[name=enabled]', memorialForm);
        if (checkbox && !dirtyForms.has(memorialForm)) checkbox.checked = memorial.enabled;
        text('[data-memorial-state]', memorial.active ?
          `${memorial.manual ? 'Перевірка' : 'Хвилина мовчання'} · ${memorial.remaining_seconds} с` : 'Не відтворюється');
        all('[data-memorial-play]').forEach(button => {
          button.disabled = status.on !== true || memorial.active || status.maintenance === true;
        });
        all('[data-memorial-stop]').forEach(button => {
          button.disabled = !memorial.active || status.maintenance === true;
        });
        text('[data-memorial-save]', memorial.save_failed ? 'Не вдалося зберегти. Спробуйте ще раз.' :
          memorial.saving ? 'Збереження…' : '');
        text('[data-memorial-note]', status.on !== true ? 'Матриця вимкнена. Для відтворення ввімкніть її.' :
          !memorial.time_ready ? 'Очікування часу NTP. Ручне відтворення доступне.' : '');
      }
      const airAlert = status.air_alert;
      if (overviewAir) {
        const level = airAlert?.official_level ?? (airAlert?.manual ? 'unknown' : airAlert?.level);
        const active = ['yellow', 'red', 'untyped'].includes(level);
        if (!['clear', 'yellow', 'red', 'untyped', 'unknown'].includes(level) ||
            !['enabled', 'manual', 'fresh'].every(key => typeof airAlert[key] === 'boolean')) {
          setOverviewAir('unknown', 'Немає актуальних даних');
        } else {
          const shown = airAlert.enabled && (active || airAlert.fresh) ? level : 'unknown';
          const labels = {clear: 'Тривогу не оголошено', yellow: 'Дронова загроза',
            red: 'Ракетна загроза', untyped: 'Тривога: тип загрози невідомий',
            unknown: 'Немає актуальних даних'};
          const note = airAlert.enabled && active && !airAlert.fresh ? 'Останній відомий стан · дані застаріли' :
            airAlert.manual ? 'На матриці активний ручний тест' : '';
          setOverviewAir(shown, airAlert.enabled ? labels[shown] : 'Моніторинг вимкнено', note);
        }
      }
      if (airAlertForm && airAlert && typeof airAlert === 'object' && !Array.isArray(airAlert) &&
          ['enabled', 'manual', 'fresh', 'save_failed'].every(key => typeof airAlert[key] === 'boolean') &&
          ['clear', 'yellow', 'red', 'untyped', 'unknown'].includes(airAlert.level) &&
          Number.isInteger(airAlert.remaining_seconds) && airAlert.remaining_seconds >= 0 && airAlert.remaining_seconds <= 60 &&
          (airAlert.updated_age_seconds === null || (finite(airAlert.updated_age_seconds) && airAlert.updated_age_seconds >= 0)) &&
          ['source_status', 'status', 'details'].every(key => typeof airAlert[key] === 'string')) {
        const checkbox = airAlertForm && one('input[name=enabled]', airAlertForm);
        if (checkbox && !dirtyForms.has(airAlertForm)) checkbox.checked = airAlert.enabled;
        // A stale clear response must never read as an all-clear.
        const labels = {clear: 'Тривоги не зафіксовано', yellow: 'Жовтий рівень', red: 'Червоний рівень',
          untyped: 'Тривога активна · тип загрози не уточнено', unknown: missing};
        const unknown = airAlert.level === 'unknown' || (airAlert.enabled === true && !airAlert.fresh && airAlert.level === 'clear');
        text('[data-air-alert-state]', unknown ? 'Немає актуальних даних' :
          airAlert.level === 'untyped' ? labels.untyped : airAlert.status || labels[airAlert.level]);
        text('[data-air-alert-note]', [airAlert.save_failed ? 'Не вдалося зберегти. Спробуйте ще раз.' : '',
          airAlert.source_status, airAlert.details,
          status.maintenance === true ? 'Контролер зайнятий. Тест недоступний.' :
          status.on !== true ? 'Матриця вимкнена. Для тесту ввімкніть її.' : ''].filter(Boolean).join(' · '));
        text('[data-air-alert-updated]', airAlert.updated_age_seconds === null ? 'Оновлення: ще немає даних' :
          `Оновлено ${integer.format(Math.floor(airAlert.updated_age_seconds))} с тому${airAlert.fresh ? '' : ' · дані застаріли'}`);
        text('[data-city-threat-state]', airAlert.city_demo === true ? 'Ручний тест блимання та звуку · 60 с' : airAlert.city_reported === true ? 'Є свіже повідомлення про об’єкт над містом' :
          airAlert.city_failed === true ? 'Джерело Повітряних сил тимчасово недоступне' :
          airAlert.city_fresh === true ? 'Свіжих повідомлень про об’єкти над містом не знайдено' : 'Очікування даних Повітряних сил');
        text('[data-city-threat-source]', airAlert.city_failed === true ? 'Зв’язок із каналом Повітряних сил втрачено. Підтверджений допис діє до завершення 5 хв від публікації.' : '');
        text('[data-air-alert-manual]', airAlert.manual ? `Ручний тест · ${airAlert.remaining_seconds} с` : 'Ручний тест не активний');
        all('[data-air-alert-play]').forEach(button => { button.disabled = status.on !== true || status.maintenance === true; });
        all('[data-air-alert-stop]').forEach(button => { button.disabled = !airAlert.manual || status.maintenance === true; });
      } else if (airAlertForm) {
        text('[data-air-alert-state]', 'Немає актуальних даних');
        text('[data-air-alert-updated]', 'Очікування коректних даних контролера');
        clearCityThreat();
        all('[data-air-alert-play],[data-air-alert-stop]').forEach(button => { button.disabled = true; });
      }
      updateAgents(status.agents);
      rankings.forEach(view => updateRanking(view, status[view.kind], status.agents));
      lastSnapshot = snapshotTime.format(new Date());
      snapshotNotices.forEach(node => { node.hidden = true; });
    };
