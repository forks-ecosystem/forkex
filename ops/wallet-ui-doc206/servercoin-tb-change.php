// servercoin-tb-change — просмотр wallet_db: system_wallets и wallet_requests.
// Только чтение: единственный writer обеих таблиц — server-coin (doc206).
// Секреты system_wallets (public_key/private_key/mnemonic) не раскрываются,
// показывается только факт наличия. wallet_requests — журнал аудита.
// Это тело блока blkinf00.p5 для eval(), а не самостоятельный PHP-файл.

if (!isset($_SESSION['admin_logged_in'])) {
    header('Location: v.php?ix=forkcex-admin-login');
    exit;
}

$p4 = 'wallet-db';
require('p4.php');

if (empty($dbconn)) {
    print '<div style="padding:20px;color:#900">Нет соединения с wallet_db</div>';
    return;
}

function sc_h($value) {
    return htmlspecialchars((string)$value, ENT_QUOTES, 'UTF-8');
}

function sc_short($value, $length = 10) {
    $s = (string)$value;
    if (function_exists('mb_substr')) {
        return mb_substr($s, 0, $length, 'UTF-8');
    }
    return substr($s, 0, $length);
}

function sc_secret_flag($present, $letter) {
    if ($present) {
        return '<span title="заполнено" style="display:inline-block;min-width:18px;text-align:center;'
             . 'background:#075e54;color:#fff;border-radius:4px;padding:1px 5px;margin-right:3px;font-weight:bold">'
             . $letter . '</span>';
    }
    return '<span title="пусто" style="display:inline-block;min-width:18px;text-align:center;'
         . 'background:#ddd;color:#888;border-radius:4px;padding:1px 5px;margin-right:3px">'
         . $letter . '</span>';
}

function sc_action_badge($action) {
    $colors = [
        'create'     => '#075e54',
        'send'       => '#8a5a00',
        'key_access' => '#5b2d8e',
    ];
    $color = $colors[(string)$action] ?? '#555';
    return '<span style="display:inline-block;background:' . $color . ';color:#fff;'
         . 'border-radius:4px;padding:1px 7px;font-size:12px">' . sc_h($action) . '</span>';
}

function sc_pretty_json($value) {
    if ($value === null || $value === '') {
        return null;
    }
    $raw = (string)$value;
    $decoded = json_decode($raw, true);
    if (json_last_error() !== JSON_ERROR_NONE) {
        return $raw;
    }
    $out = json_encode($decoded, JSON_PRETTY_PRINT | JSON_UNESCAPED_UNICODE | JSON_UNESCAPED_SLASHES);
    return $out === false ? $raw : $out;
}

$allowedTables = ['system_wallets', 'wallet_requests'];
$tb = isset($_GET['tb']) ? (string)$_GET['tb'] : '';
if ($tb === '' && isset($_GET['db_name'])) {
    $tb = (string)$_GET['db_name'];
}
if ($tb === '') {
    $tb = 'system_wallets';
}
if (!in_array($tb, $allowedTables, true)) {
    print '<div style="padding:20px;color:#900">Неизвестная таблица.</div>';
    return;
}

$isWallets = ($tb === 'system_wallets');
$id = isset($_GET['p0']) ? (int)$_GET['p0'] : 0;
$q  = isset($_GET['q']) ? trim((string)$_GET['q']) : '';
$walletFilter = isset($_GET['wallet_id']) ? (int)$_GET['wallet_id'] : 0;

$walletLabels = [
    'id'               => 'ID',
    'currency'         => 'Валюта',
    'network'          => 'Сеть',
    'address'          => 'Адрес',
    'user_id'          => 'user_id (exchange)',
    'external_user_id' => 'external_user_id',
    'owner_type'       => 'Тип владельца',
    'purpose'          => 'Назначение',
    'label'            => 'Метка',
    'server_name'      => 'Сервер создания',
    'server_ip'        => 'IP потребителя',
    'request_from'     => 'Приложение-источник',
    'created_at'       => 'Создан',
    'public_key'       => 'public_key',
    'private_key'      => 'private_key',
    'mnemonic'         => 'mnemonic',
];

$requestLabels = [
    'id'         => 'ID',
    'wallet_id'  => 'Кошелёк',
    'user_id'    => 'user_id',
    'action'     => 'Действие',
    'ip'         => 'IP',
    'ip_country' => 'Страна IP',
    'ip_asn'     => 'ASN',
    'user_agent' => 'User-Agent',
    'session_id' => 'Сессия',
    'metadata'   => 'Metadata',
    'created_at' => 'Создан',
    'actor_id'   => 'actor_id',
    'actor_type' => 'actor_type',
    'tx_hash'    => 'tx_hash',
    'amount'     => 'Сумма',
];

$css = <<<'CSS'
body {font-family:Arial,sans-serif;background:#f4f4f4;margin:0;}
.container {width:94%;margin:0 auto;background:#fff;padding:18px 22px 26px;border-radius:8px;
            box-shadow:0 0 10px rgba(0,0,0,.12);}
h1 {color:#333;font-size:1.35em;margin:0 0 6px;}
h2 {color:#333;font-size:1.1em;margin:18px 0 6px;}
table {border-collapse:collapse;margin-top:12px;width:100%;}
th, td {padding:7px 9px;border:1px solid #ddd;text-align:left;vertical-align:top;font-size:13px;}
th {background:#009879;color:#fff;position:sticky;top:0;}
tr:nth-child(even) td {background:#fafafa;}
tr:hover td {background:#eef7f5;}
a {color:#066;}
.mono {font-family:Consolas,monospace;word-break:break-all;}
.muted {color:#888;}
.note {margin-top:16px;padding:10px 12px;background:#fff8e1;border-left:4px solid #f0ad4e;font-size:13px;}
.warn {margin-top:16px;padding:10px 12px;background:#fdecea;border-left:4px solid #d9534f;font-size:13px;}
.badge {display:inline-block;background:#eef;border:1px solid #ccd;border-radius:4px;padding:1px 6px;font-size:12px;}
.search {margin:10px 0;}
.search input {font-size:14px;padding:5px 8px;border:1px solid #ccc;border-radius:4px;width:320px;}
.search button {font-size:14px;padding:5px 12px;border:0;border-radius:4px;background:#075e54;color:#fff;cursor:pointer;}
.back-btn {display:inline-block;margin:0 6px 8px 0;padding:5px 10px;background:#158;color:#fff;
           text-decoration:none;border-radius:4px;font-size:13px;}
.back-btn:hover {background:#0056b3;}
.tabs {margin:4px 0 14px;border-bottom:2px solid #ddd;}
.tabs a {display:inline-block;padding:7px 16px;margin-right:4px;text-decoration:none;color:#555;
         border-radius:6px 6px 0 0;font-size:14px;}
.tabs a.active {background:#009879;color:#fff;}
.tabs a:hover {background:#e6f2ef;}
.tabs a.active:hover {background:#009879;}
pre.json {margin:0;padding:8px;background:#f7f7f7;border:1px solid #e0e0e0;border-radius:4px;
          font-size:12px;max-height:320px;overflow:auto;white-space:pre-wrap;word-break:break-word;}
.filter {margin:8px 0;padding:8px 10px;background:#eef7f5;border-left:4px solid #009879;font-size:13px;}
.count {color:#666;font-size:13px;}
CSS;

print '<!DOCTYPE html><html lang="ru"><head><meta charset="UTF-8">'
    . '<meta name="viewport" content="width=device-width,initial-scale=1.0">'
    . '<title>server-coin — ' . sc_h($tb) . '</title><style>' . $css . '</style></head><body>'
    . '<div class="container">';

print '<div class="tabs">'
    . '<a class="tab' . ($isWallets ? ' active' : '') . '" href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets">Кошельки</a>'
    . '<a class="tab' . (!$isWallets ? ' active' : '') . '" href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests">Запросы</a>'
    . '</div>';

if ($id > 0 && $isWallets) {
    $sql = "SELECT id, currency, network, address, user_id, external_user_id,
                   owner_type, purpose, label, server_name,
                   host(server_ip) AS server_ip, request_from, created_at,
                   (public_key  IS NOT NULL) AS has_public_key,
                   (private_key IS NOT NULL) AS has_private_key,
                   (mnemonic    IS NOT NULL) AS has_mnemonic
              FROM system_wallets WHERE id = $1";
    $res = pg_query_params($dbconn, $sql, [$id]);

    if (!$res) {
        print '<div style="color:#900">Ошибка запроса: ' . sc_h(pg_last_error($dbconn)) . '</div>';
    } elseif (pg_num_rows($res) === 0) {
        print '<h1>Запись не найдена</h1>'
            . '<p class="muted">В system_wallets нет записи с id=' . sc_h($id) . '.</p>';
    } else {
        $row = pg_fetch_assoc($res);
        $row['public_key']  = $row['has_public_key']  ? 'скрыто (заполнено)' : '—';
        $row['private_key'] = $row['has_private_key'] ? 'скрыто (заполнено)' : '—';
        $row['mnemonic']    = $row['has_mnemonic']    ? 'скрыто (заполнено)' : '—';

        print '<h1>system_wallets — запись #' . sc_h($row['id']) . '</h1>'
            . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets">&larr; К списку</a>'
            . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests&amp;wallet_id=' . (int)$row['id'] . '">Запросы кошелька</a>'
            . '<table><thead><tr><th style="width:42px">#</th><th style="width:210px">Поле</th>'
            . '<th>Значение</th></tr></thead><tbody>';

        $i = 0;
        foreach ($walletLabels as $field => $label) {
            if (!array_key_exists($field, $row)) {
                continue;
            }
            $i++;
            $value = $row[$field];
            $isSecret = in_array($field, ['public_key', 'private_key', 'mnemonic'], true);
            if ($value === null || $value === '') {
                $valueHtml = '<span class="muted">—</span>';
            } elseif ($isSecret) {
                $valueHtml = '<span class="muted">' . sc_h($value) . '</span>';
            } else {
                $valueHtml = sc_h($value);
            }
            print '<tr><td class="muted">' . $i . '</td><td>' . sc_h($label) . '</td>'
                . '<td class="mono">' . $valueHtml . '</td></tr>';
        }

        print '</tbody></table>';

        $reqSql = "SELECT id, action::text AS action, amount::text AS amount, tx_hash,
                          actor_type, created_at
                     FROM wallet_requests
                    WHERE wallet_id = $1
                    ORDER BY id DESC LIMIT 50";
        $reqRes = pg_query_params($dbconn, $reqSql, [(int)$row['id']]);

        print '<h2>Запросы кошелька (последние 50)</h2>';
        if (!$reqRes) {
            print '<div style="color:#900">Ошибка запроса: ' . sc_h(pg_last_error($dbconn)) . '</div>';
        } elseif (pg_num_rows($reqRes) === 0) {
            print '<p class="muted">Запросов нет.</p>';
        } else {
            print '<table><thead><tr><th>ID</th><th>Действие</th><th>Сумма</th>'
                . '<th>tx_hash</th><th>actor_type</th><th>Создан</th></tr></thead><tbody>';
            while ($r = pg_fetch_assoc($reqRes)) {
                $tx = $r['tx_hash'] !== null && $r['tx_hash'] !== ''
                    ? '<span class="mono" title="' . sc_h($r['tx_hash']) . '">' . sc_h(sc_short($r['tx_hash'], 18)) . '</span>'
                    : '<span class="muted">—</span>';
                print '<tr>'
                    . '<td><a href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests&amp;p0=' . (int)$r['id'] . '">' . (int)$r['id'] . '</a></td>'
                    . '<td>' . sc_action_badge($r['action']) . '</td>'
                    . '<td class="mono">' . ($r['amount'] !== null && $r['amount'] !== '' ? sc_h($r['amount']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . $tx . '</td>'
                    . '<td>' . sc_h($r['actor_type']) . '</td>'
                    . '<td>' . sc_h($r['created_at']) . '</td>'
                    . '</tr>';
            }
            print '</tbody></table>';
        }

        print '<div class="note">Секреты в UI не раскрываются. Изменения полей выполняет только '
            . '<b>server-coin</b> (doc206); этот блок — режим просмотра.</div>';
    }
} elseif ($id > 0 && !$isWallets) {
    $sql = "SELECT id, wallet_id, user_id, action::text AS action, host(ip) AS ip,
                   ip_country, ip_asn, user_agent, session_id, metadata,
                   created_at, actor_id, actor_type, tx_hash, amount::text AS amount
              FROM wallet_requests WHERE id = $1";
    $res = pg_query_params($dbconn, $sql, [$id]);

    if (!$res) {
        print '<div style="color:#900">Ошибка запроса: ' . sc_h(pg_last_error($dbconn)) . '</div>';
    } elseif (pg_num_rows($res) === 0) {
        print '<h1>Запись не найдена</h1>'
            . '<p class="muted">В wallet_requests нет записи с id=' . sc_h($id) . '.</p>';
    } else {
        $row = pg_fetch_assoc($res);
        $rendered = [];
        $rendered['wallet_id'] = '<a href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets&amp;p0=' . (int)$row['wallet_id'] . '">'
            . (int)$row['wallet_id'] . '</a>';
        $rendered['action'] = sc_action_badge($row['action']);
        if ($row['metadata'] !== null && $row['metadata'] !== '') {
            $rendered['metadata'] = '<pre class="json">' . sc_h(sc_pretty_json($row['metadata'])) . '</pre>';
        } else {
            $rendered['metadata'] = '<span class="muted">—</span>';
        }

        print '<h1>wallet_requests — запись #' . sc_h($row['id']) . '</h1>'
            . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests">&larr; К списку</a>'
            . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets&amp;p0=' . (int)$row['wallet_id'] . '">Кошелёк #' . (int)$row['wallet_id'] . '</a>'
            . '<table><thead><tr><th style="width:42px">#</th><th style="width:210px">Поле</th>'
            . '<th>Значение</th></tr></thead><tbody>';

        $i = 0;
        foreach ($requestLabels as $field => $label) {
            if (!array_key_exists($field, $row)) {
                continue;
            }
            $i++;
            $value = $row[$field];
            if (array_key_exists($field, $rendered)) {
                $valueHtml = $rendered[$field];
            } elseif ($value === null || $value === '') {
                $valueHtml = '<span class="muted">—</span>';
            } else {
                $valueHtml = sc_h($value);
            }
            $cellClass = ($field === 'metadata') ? '' : ' class="mono"';
            print '<tr><td class="muted">' . $i . '</td><td>' . sc_h($label) . '</td>'
                . '<td' . $cellClass . '>' . $valueHtml . '</td></tr>';
        }

        print '</tbody></table>'
            . '<div class="warn">wallet_requests — журнал аудита. Записи не редактируются и не удаляются из UI; '
            . 'изменения возможны только через контролируемые операции server-coin.</div>';
    }
} elseif ($isWallets) {
    print '<h1>system_wallets — server-coin</h1>'
        . '<form class="search" method="get" action="v.php">'
        . '<input type="hidden" name="ix" value="servercoin-tb-change">'
        . '<input type="hidden" name="tb" value="system_wallets">'
        . '<input type="search" name="q" value="' . sc_h($q) . '" '
        . 'placeholder="id, адрес, метка, external_user_id"> '
        . '<button type="submit">Найти</button> '
        . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets">Сбросить</a>'
        . '</form>';

    $sql = "SELECT id, currency, network, address, user_id, external_user_id,
                   owner_type, purpose, label, server_name,
                   host(server_ip) AS server_ip, request_from, created_at,
                   (public_key  IS NOT NULL) AS has_public_key,
                   (private_key IS NOT NULL) AS has_private_key,
                   (mnemonic    IS NOT NULL) AS has_mnemonic
              FROM system_wallets
             WHERE ($1 = ''
                    OR id::text = $1
                    OR address ILIKE '%' || $1 || '%'
                    OR label ILIKE '%' || $1 || '%'
                    OR external_user_id ILIKE '%' || $1 || '%')
             ORDER BY id DESC LIMIT 300";
    $res = pg_query_params($dbconn, $sql, [$q]);

    if (!$res) {
        print '<div style="color:#900">Ошибка запроса: ' . sc_h(pg_last_error($dbconn)) . '</div>';
    } else {
        $count = pg_num_rows($res);
        print '<p class="count">Показано записей: ' . $count . ' (не более 300, новые сверху)</p>';

        if ($count === 0) {
            print '<p>Ничего не найдено.</p>';
        } else {
            print '<table><thead><tr>'
                . '<th>ID</th><th>Валюта</th><th>Сеть</th><th>Адрес</th>'
                . '<th>Владелец</th><th>Назначение</th><th>Метка</th>'
                . '<th>user_id / external</th><th>Сервер</th><th>IP</th>'
                . '<th>Откуда</th><th>Создан</th><th title="P=public_key, K=private_key, M=mnemonic">Секреты</th>'
                . '</tr></thead><tbody>';

            while ($p = pg_fetch_assoc($res)) {
                $address = $p['address'] ? sc_h($p['address']) : '<span class="muted">—</span>';
                $owner = sc_h($p['owner_type'] ?: '—');
                $userRef = $p['user_id'] !== null && $p['user_id'] !== ''
                    ? sc_h($p['user_id'])
                    : '<span class="muted">—</span>';
                if ($p['external_user_id'] !== null && $p['external_user_id'] !== '') {
                    $userRef .= '<br><span class="badge">' . sc_h($p['external_user_id']) . '</span>';
                }
                $secrets = sc_secret_flag($p['has_public_key'], 'P')
                         . sc_secret_flag($p['has_private_key'], 'K')
                         . sc_secret_flag($p['has_mnemonic'], 'M');

                print '<tr>'
                    . '<td><a href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets&amp;p0=' . (int)$p['id'] . '">'
                    . (int)$p['id'] . '</a></td>'
                    . '<td>' . sc_h($p['currency']) . '</td>'
                    . '<td>' . sc_h($p['network']) . '</td>'
                    . '<td class="mono">' . $address . '</td>'
                    . '<td>' . $owner . '</td>'
                    . '<td>' . ($p['purpose'] !== null && $p['purpose'] !== '' ? sc_h($p['purpose']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . ($p['label'] !== null && $p['label'] !== '' ? sc_h($p['label']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . $userRef . '</td>'
                    . '<td>' . ($p['server_name'] !== null && $p['server_name'] !== '' ? sc_h($p['server_name']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . ($p['server_ip'] !== null && $p['server_ip'] !== '' ? sc_h($p['server_ip']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . ($p['request_from'] !== null && $p['request_from'] !== '' ? sc_h($p['request_from']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . sc_h($p['created_at']) . '</td>'
                    . '<td>' . $secrets . '</td>'
                    . '</tr>';
            }

            print '</tbody></table>';
        }
    }

    print '<div class="note">Секреты в UI не раскрываются (P/K/M — только наличие). '
        . 'Единственный writer system_wallets — <b>server-coin</b>; '
        . 'агент заполняет все поля при создании кошелька. '
        . 'Запросы кошелька открываются по ссылке «Запросы кошелька» в карточке.</div>';
} else {
    print '<h1>wallet_requests — server-coin</h1>'
        . '<form class="search" method="get" action="v.php">'
        . '<input type="hidden" name="ix" value="servercoin-tb-change">'
        . '<input type="hidden" name="tb" value="wallet_requests">'
        . '<input type="search" name="q" value="' . sc_h($q) . '" '
        . 'placeholder="id, wallet_id, action, tx_hash, user_agent, metadata"> '
        . '<button type="submit">Найти</button> '
        . '<a class="back-btn" href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests">Сбросить</a>'
        . '</form>';

    if ($walletFilter > 0) {
        print '<div class="filter">Фильтр по кошельку <b>#' . $walletFilter . '</b> '
            . '<a class="back-btn" style="padding:2px 8px" href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests">Показать все</a></div>';
    }

    $sql = "SELECT id, wallet_id, action::text AS action, user_id, actor_type,
                   amount::text AS amount, tx_hash, host(ip) AS ip, user_agent,
                   created_at, metadata
              FROM wallet_requests
             WHERE ($1 = ''
                    OR id::text = $1
                    OR wallet_id::text = $1
                    OR action::text ILIKE '%' || $1 || '%'
                    OR coalesce(tx_hash, '') ILIKE '%' || $1 || '%'
                    OR coalesce(user_agent, '') ILIKE '%' || $1 || '%'
                    OR coalesce(metadata::text, '') ILIKE '%' || $1 || '%')
               AND ($2 = 0 OR wallet_id = $2)
             ORDER BY id DESC LIMIT 300";
    $res = pg_query_params($dbconn, $sql, [$q, $walletFilter]);

    if (!$res) {
        print '<div style="color:#900">Ошибка запроса: ' . sc_h(pg_last_error($dbconn)) . '</div>';
    } else {
        $count = pg_num_rows($res);
        print '<p class="count">Показано записей: ' . $count . ' (не более 300, новые сверху)</p>';

        if ($count === 0) {
            print '<p>Ничего не найдено.</p>';
        } else {
            print '<table><thead><tr>'
                . '<th>ID</th><th>Кошелёк</th><th>Действие</th><th>user_id</th>'
                . '<th>Сумма</th><th>tx_hash</th><th>IP</th><th>User-Agent</th>'
                . '<th>Создан</th><th>Metadata</th>'
                . '</tr></thead><tbody>';

            while ($r = pg_fetch_assoc($res)) {
                $tx = $r['tx_hash'] !== null && $r['tx_hash'] !== ''
                    ? '<span class="mono" title="' . sc_h($r['tx_hash']) . '">' . sc_h(sc_short($r['tx_hash'], 14)) . '</span>'
                    : '<span class="muted">—</span>';
                $meta = $r['metadata'] !== null && $r['metadata'] !== ''
                    ? '<span class="mono" title="' . sc_h($r['metadata']) . '">' . sc_h(sc_short($r['metadata'], 40)) . '</span>'
                    : '<span class="muted">—</span>';
                $ua = $r['user_agent'] !== null && $r['user_agent'] !== ''
                    ? '<span title="' . sc_h($r['user_agent']) . '">' . sc_h(sc_short($r['user_agent'], 24)) . '</span>'
                    : '<span class="muted">—</span>';

                print '<tr>'
                    . '<td><a href="v.php?ix=servercoin-tb-change&amp;tb=wallet_requests&amp;p0=' . (int)$r['id'] . '">'
                    . (int)$r['id'] . '</a></td>'
                    . '<td><a href="v.php?ix=servercoin-tb-change&amp;tb=system_wallets&amp;p0=' . (int)$r['wallet_id'] . '">'
                    . (int)$r['wallet_id'] . '</a></td>'
                    . '<td>' . sc_action_badge($r['action']) . '</td>'
                    . '<td>' . ($r['user_id'] !== null && $r['user_id'] !== '' ? sc_h($r['user_id']) : '<span class="muted">—</span>') . '</td>'
                    . '<td class="mono">' . ($r['amount'] !== null && $r['amount'] !== '' ? sc_h($r['amount']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . $tx . '</td>'
                    . '<td class="mono">' . ($r['ip'] !== null && $r['ip'] !== '' ? sc_h($r['ip']) : '<span class="muted">—</span>') . '</td>'
                    . '<td>' . $ua . '</td>'
                    . '<td>' . sc_h($r['created_at']) . '</td>'
                    . '<td>' . $meta . '</td>'
                    . '</tr>';
            }

            print '</tbody></table>';
        }
    }

    print '<div class="note">wallet_requests — журнал аудита server-coin. '
        . 'Редактирование и удаление из UI не выполняются; '
        . 'все изменения проходят только через контролируемые операции server-coin.</div>';
}

print '</div></body></html>';
