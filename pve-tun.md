# PVE / LXC 开启 TUN

> 只写 TUN 直通步骤与安装入口，其余以 [README.md](./README.md) 为准。

容器默认没有 `/dev/net/tun`，先直通，否则 TUN 透明代理起不来。按 PVE 版本选方式：

| PVE 版本 | 直通方式 |
|---|---|
| 8.2 及以上 | 面板「直通设备」，或命令行 `pct set` |
| 8.1 | 命令行 / API `pct set`（面板无直通设备入口） |
| 7.x 与 8.0 | 手动编辑容器配置文件 |

## 一、PVE 8.2 及以上：面板直通

### 1. 创建 LXC 容器

在 PVE 创建容器后先不要启动。

### 2. 添加直通设备

选中容器，鼠标依次点击 **资源 - 添加 - 直通设备（Device Passthrough）**：

![PVE 8.2 及以上添加直通设备](https://github.com/user-attachments/assets/f185b446-cc76-4337-817b-0139f688445f)

### 3. 填入 /dev/net/tun

设备填 `/dev/net/tun`，确认后启动容器：

![填写 /dev/net/tun](https://github.com/user-attachments/assets/7ad8bb51-d593-439a-9fdf-2649d3f44e82)

## 二、PVE 8.1 及以上：命令行直通

8.1 面板没有直通入口，在 PVE 节点 root 执行，`100` 换成实际 CT ID：

```bash
pct set 100 -dev0 /dev/net/tun
pct reboot 100
```

`pct set` 把 `dev0: /dev/net/tun` 写进容器配置，cgroup 权限由 PVE 处理，非特权容器也适用。

- 确认写入结果：`pct config 100`
- 撤销直通：`pct set 100 --delete dev0`
- `pct reboot` 会关闭容器再启动，以使改动生效；也可在面板上点「重启」

## 三、PVE 7.x 与 8.0：手动编辑容器配置

这两个版本不支持 `dev0`，手工改容器配置。打开 PVE 节点 Shell：

![PVE 节点 Shell](https://github.com/user-attachments/assets/ba043dca-b12b-4b92-963c-4f809305ec11)

编辑容器配置，把 `100` 换成实际 CT ID：

```bash
nano /etc/pve/lxc/100.conf
```

在文件末尾追加，保存后重启容器：

```conf
lxc.cgroup2.devices.allow: c 10:200 rwm
lxc.mount.entry: /dev/net/tun dev/net/tun none bind,create=file
```

> cgroup v1 的老系统（PVE 6.x 及更早）把第一行写成 `lxc.cgroup.devices.allow: c 10:200 rwm`。

## 四、确认设备已直通

启动容器后，在**容器内**执行：

```bash
ls -l /dev/net/tun
```

看到设备节点即成功。没有的话 TUN 不可用、透明代理失效，`7890` 端口代理不受影响。

## 五、安装 mihomo

以 root 身份在容器内执行：

```bash
bash <(curl -fsSL https://raw.githubusercontent.com/Abcd789JK/mihomo_scripts/main/install.sh)
```

脚本固定从 `main` 分支获取。

装完执行 `mihomo` 进入菜单，**10 配置管理 → 1 新增机场订阅** 填入订阅链接。面板地址与密钥在安装结束的横幅里打印，之后可在菜单 **10 → 5** 查看。

## 六、下一步

依赖、换源、覆盖安装、卸载、常见问题：见 [README.md](./README.md)。
