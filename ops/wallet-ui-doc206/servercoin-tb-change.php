// servercoin-tb-change — просмотр записей wallet_db.system_wallets.
// Только чтение: единственный writer таблицы — server-coin (doc206).
// Секреты (public_key/private_key/mnemonic) не показываем, только факт наличия.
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

$fieldLabels = [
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

$id = isset($_GET['p0']) ? (int)$_GET['p0'] : 0;
$q  = isset($_GET['q']) ? trim((string)$_GET['q']) : '';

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
.badge {display:inline-block;background:#eef;border:1px solid #ccd;border-radius:4px;padding:1px 6px;font-size:12px;}
.search {margin:10px 0;}
.search input {font-size:14px;padding:5px 8px;border:1px solid #ccc;border-radius:4px;width:320px;}
.search button {font-size:14px;padding:5px 12px;border:0;border-radius:4px;background:#075e54;color:#fff;cursor:pointer;}
.back-btn {display:inline-block;margin:0 6px 8px 0;padding:5px 10px;background:#158;color:#fff;
           text-decoration:none;border-radius:4px;font-size:13px;}
.back-btn:hover {background:#0056b3;}
CSS;

print '<!DOCTYPE html><html lang="ru"><head><meta charset="UTF-8">'
    . '<meta name="viewport" content="width=device-width,initial-scale=1.0">'
    . '<title>system_wallets — server-coin</title><style>' . $css . '</style></head><body>'
    . '<div class="container">';

if ($id > 0) {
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
            . '<a class="back-btn" href="v.php?ix=servercoin-tb-change">&larr; К списку</a>'
            . '<a class="back-btn" href="v.php?ix=wallet-tb-system_wallets">Таблица</a>'
            . '<table><thead><tr><th style="width:42px">#</th><th style="width:210px">Поле</th>'
            . '<th>Значение</th></tr></thead><tbody>';

        $i = 0;
        foreach ($fieldLabels as $field => $label) {
            $i++;
            if (!array_key_exists($field, $row)) {
                continue;
            }
            $value = $row[$field];
            $isSecret = in_array($field, ['public_key', 'private_key', 'mnemonic'], true);
            if ($value === null || $value === '') {
                $value = '<span class="muted">—</span>';
            } elseif ($isSecret) {
                $value = '<span class="muted">' . sc_h($value) . '</span>';
            } else {
                $value = sc_h($value);
            }
            print '<tr><td class="muted">' . $i . '</td><td>' . sc_h($label) . '</td>'
                . '<td class="mono">' . $value . '</td></tr>';
        }

        print '</tbody></table>'
            . '<div class="note">Секреты в UI не раскрываются. Изменения полей выполняет только '
            . '<b>server-coin</b> (doc206); этот блок — режим просмотра.</div>';
    }
} else {
    print '<h1>system_wallets — server-coin</h1>'
        . '<a class="back-btn" href="v.php?ix=wallet-tb-system_wallets">Таблица</a>'
        . '<form class="search" method="get" action="v.php">'
        . '<input type="hidden" name="ix" value="servercoin-tb-change">'
        . '<input type="search" name="q" value="' . sc_h($q) . '" '
        . 'placeholder="id, адрес, метка, external_user_id"> '
        . '<button type="submit">Найти</button> '
        . '<a class="back-btn" href="v.php?ix=servercoin-tb-change">Сбросить</a>'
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
        print '<p class="muted">Показано записей: ' . $count . ' (не более 300, новые сверху)</p>';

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
                    . '<td><a href="v.php?ix=servercoin-tb-change&amp;p0=' . (int)$p['id'] . '">'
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
        . 'агент заполняет все поля при создании кошелька.</div>';
}

print '</div></body></html>';
