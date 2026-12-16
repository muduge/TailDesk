import 'dart:async';
import 'dart:io';
import 'dart:convert';

import 'package:auto_size_text/auto_size_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:taildesk/common.dart';
import 'package:taildesk/common/taildesk_share_settings.dart';
import 'package:taildesk/common/taildesk_startup.dart';
import 'package:taildesk/common/widgets/animated_rotation_widget.dart';
import 'package:taildesk/common/widgets/custom_password.dart';
import 'package:taildesk/common/widgets/id_text.dart';
import 'package:taildesk/consts.dart';
import 'package:taildesk/desktop/macos_permission_guide.dart';
import 'package:taildesk/desktop/pages/connection_page.dart';
import 'package:taildesk/desktop/pages/desktop_setting_page.dart';
import 'package:taildesk/desktop/pages/desktop_tab_page.dart';
import 'package:taildesk/desktop/widgets/desktop_sidebar.dart';
import 'package:taildesk/desktop/widgets/update_progress.dart';
import 'package:taildesk/models/platform_model.dart';
import 'package:taildesk/models/server_model.dart';
import 'package:taildesk/models/state_model.dart';
import 'package:taildesk/utils/multi_window_manager.dart';
import 'package:taildesk/utils/platform_channel.dart';
import 'package:get/get.dart';
import 'package:password_strength/password_strength.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';
import 'package:window_size/window_size.dart' as window_size;
import '../widgets/button.dart';
import 'taildesk_native_home_page.dart';

class DesktopHomePage extends StatefulWidget {
  const DesktopHomePage({Key? key}) : super(key: key);

  @override
  State<DesktopHomePage> createState() => _DesktopHomePageState();
}

const borderColor = Color(0xFF2F65BA);

class _DesktopHomePageState extends State<DesktopHomePage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  final _leftPaneScrollController = ScrollController();
  final _taildeskInitialInput = TailDeskStartup.takeTarget();
  String _savedSidebarWidth = '';

  @override
  bool get wantKeepAlive => true;
  var systemError = '';
  StreamSubscription? _uniLinksSubscription;
  var svcStopped = false.obs;
  var watchIsCanScreenRecording = false;
  var watchIsProcessTrust = false;
  var watchIsInputMonitoring = false;
  var _screenRecordingRestartPrompted = false;
  var watchIsCanRecordAudio = false;
  Timer? _updateTimer;
  bool isCardClosed = false;

  final RxBool _editHover = false.obs;
  final RxBool _block = false.obs;

  final GlobalKey _childKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isIncomingOnly = bind.isIncomingOnly();
    final isOutgoingOnly = bind.isOutgoingOnly();
    final tailDesk = bind.mainGetAppNameSync() == 'TailDesk';
    final narrow = MediaQuery.sizeOf(context).width < 800;
    final defaultWidth = isIncomingOnly
        ? 280.0
        : (tailDesk && !narrow
            ? kDesktopSidebarDefaultWidth
            : kDesktopSidebarMinWidth);
    return _buildBlock(
      child: DesktopSidebarScaffold(
        savedWidth: _savedSidebarWidth,
        defaultWidth: defaultWidth,
        onSave: (value) {
          unawaited(bind.mainSetLocalOption(
              key: kDesktopSidebarWidthOption, value: value));
        },
        scrollController: _leftPaneScrollController,
        split: !isIncomingOnly,
        fixedWidth: 280,
        columnKey: _childKey,
        background: Theme.of(context).colorScheme.background,
        overlay: isOutgoingOnly ? _outgoingSettingsButton(context) : null,
        leftChildren: [
          ChangeNotifierProvider.value(
            value: gFFI.serverModel,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _leftPaneChildren(
                  context, isIncomingOnly, isOutgoingOnly, tailDesk),
            ),
          ),
        ],
        right:
            isIncomingOnly ? const SizedBox.shrink() : buildRightPane(context),
      ),
    );
  }

  Widget _buildBlock({required Widget child}) {
    return buildRemoteBlock(
        block: _block, mask: true, use: canBeBlocked, child: child);
  }

  List<Widget> _leftPaneChildren(BuildContext context, bool isIncomingOnly,
      bool isOutgoingOnly, bool tailDesk) {
    final children = <Widget>[
      if (!isOutgoingOnly) buildPresetPasswordWarning(),
      if (!tailDesk)
        Align(
          alignment: Alignment.center,
          child: loadLogo(),
        ),
      if (!tailDesk) buildTip(context),
      if (!isOutgoingOnly && tailDesk) _tailDeskQrPane(),
      if (!isOutgoingOnly && !tailDesk) buildIDBoard(context),
      if (!isOutgoingOnly && !tailDesk) buildPasswordBoard(context),
      Obx(() => buildHelpCards(stateGlobal.updateUrl.value)),
    ];
    if (isIncomingOnly) {
      children.addAll([
        Divider(),
        OnlineStatusWidget(
          onSvcStatusChanged: () {
            if (isInHomePage()) {
              Future.delayed(Duration(milliseconds: 300), () {
                _updateWindowSize();
              });
            }
          },
        ).marginOnly(bottom: 6, right: 6)
      ]);
    }
    return children;
  }

  Widget _outgoingSettingsButton(BuildContext context) {
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    return Positioned(
      bottom: 6,
      left: 12,
      child: Align(
        alignment: Alignment.centerLeft,
        child: InkWell(
          child: Obx(
            () => Icon(
              Icons.settings,
              color:
                  _editHover.value ? textColor : Colors.grey.withOpacity(0.5),
              size: 22,
            ),
          ),
          onTap: () => {
            if (DesktopSettingPage.tabKeys.isNotEmpty)
              {DesktopSettingPage.switch2page(DesktopSettingPage.tabKeys[0])}
          },
          onHover: (value) => _editHover.value = value,
        ),
      ),
    );
  }

  buildRightPane(BuildContext context) {
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ConnectionPage(initialInput: _taildeskInitialInput),
    );
  }

  Widget _tailDeskQrPane() {
    return TailDeskNativeHomePage(
      hostOnly: true,
      sidePane: true,
      onStart: () => start_service(true),
      onStop: () => start_service(false),
      shareSettings: tailDeskShareSettingsAllowed()
          ? TailDeskShareSettings(
              openSetPassword: setPasswordDialog,
            )
          : null,
    );
  }

  buildIDBoard(BuildContext context) {
    final model = gFFI.serverModel;
    return Container(
      margin: const EdgeInsets.only(left: 20, right: 11),
      height: 57,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Container(
            width: 2,
            decoration: const BoxDecoration(color: MyTheme.accent),
          ).marginOnly(top: 5),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    height: 25,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          translate("ID"),
                          style: TextStyle(
                              fontSize: 14,
                              color: Theme.of(context)
                                  .textTheme
                                  .titleLarge
                                  ?.color
                                  ?.withOpacity(0.5)),
                        ).marginOnly(top: 5),
                        buildPopupMenu(context)
                      ],
                    ),
                  ),
                  Flexible(
                    child: GestureDetector(
                      onDoubleTap: () {
                        Clipboard.setData(
                            ClipboardData(text: model.serverId.text));
                        showToast(translate("Copied"));
                      },
                      child: ValueListenableBuilder<TextEditingValue>(
                        valueListenable: model.serverId,
                        builder: (context, value, _) => IdText(
                          value.text,
                          style: const TextStyle(fontSize: 22),
                        ),
                      ),
                    ),
                  )
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildPopupMenu(BuildContext context) {
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    RxBool hover = false.obs;
    return InkWell(
      onTap: DesktopTabPage.onAddSetting,
      child: Tooltip(
        message: translate('Settings'),
        child: Obx(
          () => CircleAvatar(
            radius: 15,
            backgroundColor: hover.value
                ? Theme.of(context).scaffoldBackgroundColor
                : Theme.of(context).colorScheme.background,
            child: Icon(
              Icons.more_vert_outlined,
              size: 20,
              color: hover.value ? textColor : textColor?.withOpacity(0.5),
            ),
          ),
        ),
      ),
      onHover: (value) => hover.value = value,
    );
  }

  buildPasswordBoard(BuildContext context) {
    return ChangeNotifierProvider.value(
        value: gFFI.serverModel,
        child: Consumer<ServerModel>(
          builder: (context, model, child) {
            return buildPasswordBoard2(context, model);
          },
        ));
  }

  buildPasswordBoard2(BuildContext context, ServerModel model) {
    RxBool refreshHover = false.obs;
    RxBool editHover = false.obs;
    final textColor = Theme.of(context).textTheme.titleLarge?.color;
    final showOneTime = model.approveMode != 'click' &&
        model.verificationMethod != kUsePermanentPassword;
    return Container(
      margin: EdgeInsets.only(left: 20.0, right: 16, top: 13, bottom: 13),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Container(
            width: 2,
            height: 52,
            decoration: BoxDecoration(color: MyTheme.accent),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(left: 7),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  AutoSizeText(
                    translate("One-time Password"),
                    style: TextStyle(
                        fontSize: 14, color: textColor?.withOpacity(0.5)),
                    maxLines: 1,
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          onDoubleTap: () {
                            if (showOneTime) {
                              Clipboard.setData(
                                  ClipboardData(text: model.serverPasswd.text));
                              showToast(translate("Copied"));
                            }
                          },
                          child: TextFormField(
                            controller: model.serverPasswd,
                            readOnly: true,
                            decoration: InputDecoration(
                              border: InputBorder.none,
                              contentPadding:
                                  EdgeInsets.only(top: 14, bottom: 10),
                            ),
                            style: TextStyle(fontSize: 15),
                          ).workaroundFreezeLinuxMint(),
                        ),
                      ),
                      if (showOneTime)
                        AnimatedRotationWidget(
                          onPressed: () => bind.mainUpdateTemporaryPassword(),
                          child: Tooltip(
                            message: translate('Refresh Password'),
                            child: Obx(() => RotatedBox(
                                quarterTurns: 2,
                                child: Icon(
                                  Icons.refresh,
                                  color: refreshHover.value
                                      ? textColor
                                      : Color(0xFFDDDDDD),
                                  size: 22,
                                ))),
                          ),
                          onHover: (value) => refreshHover.value = value,
                        ).marginOnly(right: 8, top: 4),
                      if (!bind.isDisableSettings())
                        InkWell(
                          child: Tooltip(
                            message: translate('Change Password'),
                            child: Obx(
                              () => Icon(
                                Icons.edit,
                                color: editHover.value
                                    ? textColor
                                    : Color(0xFFDDDDDD),
                                size: 22,
                              ).marginOnly(right: 8, top: 4),
                            ),
                          ),
                          onTap: () => DesktopSettingPage.switch2page(
                              SettingsTabKey.safety),
                          onHover: (value) => editHover.value = value,
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  buildTip(BuildContext context) {
    final isOutgoingOnly = bind.isOutgoingOnly();
    return Padding(
      padding:
          const EdgeInsets.only(left: 20.0, right: 16, top: 16.0, bottom: 5),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Column(
            children: [
              if (!isOutgoingOnly)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    translate("Your Desktop"),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
            ],
          ),
          SizedBox(
            height: 10.0,
          ),
          if (!isOutgoingOnly)
            Text(
              translate("desk_tip"),
              overflow: TextOverflow.clip,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (isOutgoingOnly)
            Text(
              translate("outgoing_only_desk_tip"),
              overflow: TextOverflow.clip,
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  void _requestMacPermission(String kind) {
    switch (kind) {
      case 'screen':
        bind.mainIsCanScreenRecording(prompt: true);
        watchIsCanScreenRecording = true;
        _screenRecordingRestartPrompted = false;
        break;
      case 'accessibility':
        bind.mainIsProcessTrusted(prompt: true);
        watchIsProcessTrust = true;
        break;
      case 'input':
        bind.mainIsCanInputMonitoring(prompt: true);
        watchIsInputMonitoring = true;
        break;
      default:
        return;
    }
    bind.mainShowPermissionGuide(kind: kind);
  }

  Future<void> _promptScreenRecordingRestart() async {
    if (!mounted) return;
    final restart = await showDialog<bool>(
      context: context,
      builder: (ctx) => CustomAlertDialog(
        title: const Icon(Icons.fiber_manual_record,
            color: Colors.redAccent, size: 22),
        content: Text(translate('Screen recording needs a restart.')),
        actions: [
          dialogButton('Later',
              onPressed: () => Navigator.pop(ctx, false), isOutline: true),
          dialogButton('Restart', onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
    if (restart == true) {
      bind.mainRelaunchApp();
    }
  }

  Widget buildHelpCards(String updateUrl) {
    if (systemError.isNotEmpty) {
      return buildInstallCard("", systemError, "", () {});
    }

    if (isWindows && !bind.isDisableInstallation()) {
      if (!bind.mainIsInstalled()) {
        return buildInstallCard(
            "", bind.isOutgoingOnly() ? "" : "install_tip", "Install",
            () async {
          await rustDeskWinManager.closeAllSubWindows();
          bind.mainGotoInstall();
        });
      } else if (bind.mainIsInstalledLowerVersion()) {
        return buildInstallCard(
            "Status", "Your installation is lower version.", "Click to upgrade",
            () async {
          await rustDeskWinManager.closeAllSubWindows();
          bind.mainUpdateMe();
        });
      }
    } else if (isMacOS) {
      final isOutgoingOnly = bind.isOutgoingOnly();
      if (!(isOutgoingOnly || bind.mainIsCanScreenRecording(prompt: false))) {
        return buildInstallCard("Permissions", "config_screen", "Configure",
            () async {
          _requestMacPermission('screen');
        });
      } else if (!isOutgoingOnly && !bind.mainIsProcessTrusted(prompt: false)) {
        return buildInstallCard("Permissions", "config_acc", "Configure",
            () async {
          _requestMacPermission('accessibility');
        });
      } else if (!bind.mainIsCanInputMonitoring(prompt: false)) {
        return buildInstallCard("Permissions", "config_input", "Configure",
            () async {
          _requestMacPermission('input');
        });
      } else if (!isOutgoingOnly &&
          !svcStopped.value &&
          bind.mainIsInstalled() &&
          !bind.mainIsInstalledDaemon(prompt: false)) {
        return buildInstallCard("", "install_daemon_tip", "Install", () async {
          bind.mainIsInstalledDaemon(prompt: true);
        });
      }
      //// Disable microphone configuration for macOS. We will request the permission when needed.
      // else if ((await osxCanRecordAudio() !=
      //     PermissionAuthorizeType.authorized)) {
      //   return buildInstallCard("Permissions", "config_microphone", "Configure",
      //       () async {
      //     osxRequestAudio();
      //     watchIsCanRecordAudio = true;
      //   });
      // }
    }
    if (!bind.isCustomClient() && updateUrl.isNotEmpty && !isCardClosed) {
      final isToUpdate = (isWindows || isMacOS) && bind.mainIsInstalled();
      String btnText = isToUpdate ? 'Update' : 'Download';
      GestureTapCallback onPressed = () async {
        await launchUrl(Uri.parse(updateUrl));
      };
      if (isToUpdate) {
        onPressed = () {
          handleUpdate(updateUrl);
        };
      }
      return buildInstallCard(
          "Status",
          "${translate("new-version-of-{${bind.mainGetAppNameSync()}}-tip")} (${bind.mainGetNewVersion()}).",
          btnText,
          onPressed,
          closeButton: true,
          help: isToUpdate ? 'Changelog' : null,
          link: isToUpdate ? updateUrl : null);
    }
    if (isLinux) {
      if (bind.isOutgoingOnly()) {
        return Container();
      }
      final LinuxCards = <Widget>[];
      if (bind.isSelinuxEnforcing()) {
        // Check is SELinux enforcing, but show user a tip of is SELinux enabled for simple.
        final keyShowSelinuxHelpTip = "show-selinux-help-tip";
        if (bind.mainGetLocalOption(key: keyShowSelinuxHelpTip) != 'N') {
          LinuxCards.add(buildInstallCard(
            "Warning",
            "selinux_tip",
            "",
            () async {},
            marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
            closeButton: true,
            closeOption: keyShowSelinuxHelpTip,
          ));
        }
      }
      if (bind.mainCurrentIsWayland()) {
        LinuxCards.add(buildInstallCard(
          "Warning",
          "wayland_experiment_tip",
          "",
          () async {},
          marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
        ));
      } else if (bind.mainIsLoginWayland()) {
        LinuxCards.add(buildInstallCard(
          "Warning",
          "Login screen using Wayland is not supported",
          "",
          () async {},
          marginTop: LinuxCards.isEmpty ? 20.0 : 5.0,
        ));
      }
      if (LinuxCards.isNotEmpty) {
        return Column(
          children: LinuxCards,
        );
      }
    }
    if (bind.isIncomingOnly()) {
      return Align(
        alignment: Alignment.centerRight,
        child: OutlinedButton(
          onPressed: () {
            SystemNavigator.pop(); // Close the application
            // https://github.com/flutter/flutter/issues/66631
            if (isWindows) {
              exit(0);
            }
          },
          child: Text(translate('Quit')),
        ),
      ).marginAll(14);
    }
    return Container();
  }

  Widget buildInstallCard(String title, String content, String btnText,
      GestureTapCallback onPressed,
      {double marginTop = 20.0,
      String? help,
      String? link,
      bool? closeButton,
      String? closeOption}) {
    if (bind.mainGetBuildinOption(key: kOptionHideHelpCards) == 'Y' &&
        content != 'install_daemon_tip') {
      return const SizedBox();
    }
    void closeCard() async {
      if (closeOption != null) {
        await bind.mainSetLocalOption(key: closeOption, value: 'N');
        if (bind.mainGetLocalOption(key: closeOption) == 'N') {
          setState(() {
            isCardClosed = true;
          });
        }
      } else {
        setState(() {
          isCardClosed = true;
        });
      }
    }

    return Stack(
      children: [
        Container(
          margin: EdgeInsets.fromLTRB(
              0, marginTop, 0, bind.isIncomingOnly() ? marginTop : 0),
          child: Container(
              decoration: BoxDecoration(
                  gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  Color.fromARGB(255, 226, 66, 188),
                  Color.fromARGB(255, 244, 114, 124),
                ],
              )),
              padding: EdgeInsets.all(20),
              child: Column(
                  mainAxisAlignment: MainAxisAlignment.start,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: (title.isNotEmpty
                          ? <Widget>[
                              Center(
                                  child: Text(
                                translate(title),
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 15),
                              ).marginOnly(bottom: 6)),
                            ]
                          : <Widget>[]) +
                      <Widget>[
                        if (content.isNotEmpty)
                          Text(
                            translate(content),
                            style: TextStyle(
                                height: 1.5,
                                color: Colors.white,
                                fontWeight: FontWeight.normal,
                                fontSize: 13),
                          ).marginOnly(bottom: 20)
                      ] +
                      (btnText.isNotEmpty
                          ? <Widget>[
                              Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    FixedWidthButton(
                                      width: 150,
                                      padding: 8,
                                      isOutline: true,
                                      text: translate(btnText),
                                      textColor: Colors.white,
                                      borderColor: Colors.white,
                                      textSize: 20,
                                      radius: 10,
                                      onTap: onPressed,
                                    )
                                  ])
                            ]
                          : <Widget>[]) +
                      (help != null
                          ? <Widget>[
                              Center(
                                  child: InkWell(
                                      onTap: () async =>
                                          await launchUrl(Uri.parse(link!)),
                                      child: Text(
                                        translate(help),
                                        style: TextStyle(
                                            decoration:
                                                TextDecoration.underline,
                                            color: Colors.white,
                                            fontSize: 12),
                                      )).marginOnly(top: 6)),
                            ]
                          : <Widget>[]))),
        ),
        if (closeButton != null && closeButton == true)
          Positioned(
            top: 18,
            right: 0,
            child: IconButton(
              icon: Icon(
                Icons.close,
                color: Colors.white,
                size: 20,
              ),
              onPressed: closeCard,
            ),
          ),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _savedSidebarWidth =
        bind.mainGetLocalOption(key: kDesktopSidebarWidthOption);
    _updateTimer = periodic_immediate(const Duration(seconds: 1), () async {
      await gFFI.serverModel.fetchID();
      final error = await bind.mainGetError();
      if (systemError != error) {
        systemError = error;
        setState(() {});
      }
      final v = await mainGetBoolOption(kOptionStopService);
      if (v != svcStopped.value) {
        svcStopped.value = v;
        setState(() {});
      }
      if (watchIsCanScreenRecording) {
        final granted = bind.mainIsCanScreenRecording(prompt: false);
        if (shouldPromptScreenRecordingRestart(
          watching: true,
          observed: granted || bind.mainScreenRecordingAccessObserved(),
          alreadyPrompted: _screenRecordingRestartPrompted,
        )) {
          _screenRecordingRestartPrompted = true;
          unawaited(_promptScreenRecordingRestart());
        }
        if (granted) {
          watchIsCanScreenRecording = false;
          setState(() {});
        }
      }
      if (watchIsProcessTrust) {
        if (bind.mainIsProcessTrusted(prompt: false)) {
          watchIsProcessTrust = false;
          setState(() {});
        }
      }
      if (watchIsInputMonitoring) {
        if (bind.mainIsCanInputMonitoring(prompt: false)) {
          watchIsInputMonitoring = false;
          // Do not notify for now.
          // Monitoring may not take effect until the process is restarted.
          // rustDeskWinManager.call(
          //     WindowType.RemoteDesktop, kWindowDisableGrabKeyboard, '');
          setState(() {});
        }
      }
      if (watchIsCanRecordAudio) {
        if (isMacOS) {
          Future.microtask(() async {
            if ((await osxCanRecordAudio() ==
                PermissionAuthorizeType.authorized)) {
              watchIsCanRecordAudio = false;
              setState(() {});
            }
          });
        } else {
          watchIsCanRecordAudio = false;
          setState(() {});
        }
      }
    });
    Get.put<RxBool>(svcStopped, tag: 'stop-service');
    rustDeskWinManager.registerActiveWindowListener(onActiveWindowChanged);

    screenToMap(window_size.Screen screen) => {
          'frame': {
            'l': screen.frame.left,
            't': screen.frame.top,
            'r': screen.frame.right,
            'b': screen.frame.bottom,
          },
          'visibleFrame': {
            'l': screen.visibleFrame.left,
            't': screen.visibleFrame.top,
            'r': screen.visibleFrame.right,
            'b': screen.visibleFrame.bottom,
          },
          'scaleFactor': screen.scaleFactor,
        };

    bool isChattyMethod(String methodName) {
      switch (methodName) {
        case kWindowBumpMouse:
          return true;
      }

      return false;
    }

    rustDeskWinManager.setMethodHandler((call, fromWindowId) async {
      if (!isChattyMethod(call.method) && call.method != kWindowConnect) {
        debugPrint(
            "[Main] call ${call.method} with args ${call.arguments} from window $fromWindowId");
      }
      if (call.method == kWindowMainWindowOnTop) {
        windowOnTop(null);
      } else if (call.method == kWindowGetScreenList) {
        return jsonEncode(
            (await window_size.getScreenList()).map(screenToMap).toList());
      } else if (call.method == kWindowActionRebuild) {
        reloadCurrentWindow();
      } else if (call.method == kWindowEventShow) {
        await rustDeskWinManager.registerActiveWindow(call.arguments["id"]);
      } else if (call.method == kWindowEventHide) {
        await rustDeskWinManager.unregisterActiveWindow(call.arguments['id']);
      } else if (call.method == kWindowConnect) {
        await connectMainDesktop(
          call.arguments['id'],
          isFileTransfer: call.arguments['isFileTransfer'],
          isViewCamera: call.arguments['isViewCamera'],
          isTerminal: call.arguments['isTerminal'],
          isTcpTunneling: call.arguments['isTcpTunneling'],
          isRDP: call.arguments['isRDP'],
          password: call.arguments['password'],
          connToken: call.arguments['connToken'],
        );
      } else if (call.method == kWindowBumpMouse) {
        return RdPlatformChannel.instance
            .bumpMouse(dx: call.arguments['dx'], dy: call.arguments['dy']);
      } else if (call.method == kWindowEventMoveTabToNewWindow) {
        final args = call.arguments.split(',');
        int? windowId;
        try {
          windowId = int.parse(args[0]);
        } catch (e) {
          debugPrint("Failed to parse window id '${call.arguments}': $e");
        }
        WindowType? windowType;
        try {
          windowType = WindowType.values.byName(args[3]);
        } catch (e) {
          debugPrint("Failed to parse window type '${call.arguments}': $e");
        }
        if (windowId != null && windowType != null) {
          await rustDeskWinManager.moveTabToNewWindow(
              windowId, args[1], args[2], windowType);
        }
      } else if (call.method == kWindowEventOpenMonitorSession) {
        final args = jsonDecode(call.arguments);
        final windowId = args['window_id'] as int;
        final peerId = args['peer_id'] as String;
        final display = args['display'] as int;
        final displayCount = args['display_count'] as int;
        final windowType = args['window_type'] as int;
        final screenRect = parseParamScreenRect(args);
        await rustDeskWinManager.openMonitorSession(
            windowId, peerId, display, displayCount, screenRect, windowType);
      } else if (call.method == kWindowEventRemoteWindowCoords) {
        final windowId = int.tryParse(call.arguments);
        if (windowId != null) {
          return jsonEncode(
              await rustDeskWinManager.getOtherRemoteWindowCoords(windowId));
        }
      }
    });
    _uniLinksSubscription = listenUniLinks();

    if (bind.isIncomingOnly()) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _updateWindowSize();
      });
    }
    WidgetsBinding.instance.addObserver(this);
  }

  _updateWindowSize() {
    RenderObject? renderObject = _childKey.currentContext?.findRenderObject();
    if (renderObject == null) {
      return;
    }
    if (renderObject is RenderBox) {
      final size = renderObject.size;
      if (size != imcomingOnlyHomeSize) {
        imcomingOnlyHomeSize = size;
        windowManager.setSize(getIncomingOnlyHomeSize());
      }
    }
  }

  @override
  void dispose() {
    _uniLinksSubscription?.cancel();
    Get.delete<RxBool>(tag: 'stop-service');
    _updateTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      shouldBeBlocked(_block, canBeBlocked);
    }
  }
}

/// 「设置密码」弹窗的外壳：只负责把统一的新弹窗主题（白卡、14 圆角、
/// 中性柔和阴影、accent 文本选区）套在旧的自绘 AlertDialog 外层。
class _TailDeskPasswordDialogShell extends CustomAlertDialog {
  const _TailDeskPasswordDialogShell({
    super.title,
    required super.content,
    super.actions,
    super.onSubmit,
    super.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: Theme.of(context).copyWith(
        dialogTheme: const DialogTheme(
          backgroundColor: Color(0xFFFFFFFF),
          elevation: 12,
          shadowColor: Color(0x240F172A),
          surfaceTintColor: Colors.transparent,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(14)),
            side: BorderSide(color: Color(0x140F172A), width: 1),
          ),
        ),
        textSelectionTheme: const TextSelectionThemeData(
          cursorColor: Color(0xFF83622A),
          selectionColor: Color(0x33EFB348),
          selectionHandleColor: Color(0xFF83622A),
        ),
      ),
      child: super.build(context),
    );
  }
}

void setPasswordDialog({VoidCallback? notEmptyCallback}) async {
  final p0 = TextEditingController(text: "");
  final p1 = TextEditingController(text: "");
  var errMsg0 = "";
  var errMsg1 = "";
  final localPasswordSet =
      (await bind.mainGetCommon(key: "local-permanent-password-set")) == "true";
  final permanentPasswordSet =
      (await bind.mainGetCommon(key: "permanent-password-set")) == "true";
  final presetPassword = permanentPasswordSet && !localPasswordSet;
  var canSubmit = false;
  final RxString rxPass = "".obs;
  final rules = [
    DigitValidationRule(),
    UppercaseValidationRule(),
    LowercaseValidationRule(),
    // SpecialCharacterValidationRule(),
    MinCharactersValidationRule(8),
  ];
  final maxLength = bind.mainMaxEncryptLen();
  final statusTip = localPasswordSet
      ? translate('password-hidden-tip')
      : (presetPassword ? translate('preset-password-in-use-tip') : '');
  final showStatusTipOnMobile =
      statusTip.isNotEmpty && !isDesktop && !isWebDesktop;

  gFFI.dialogManager.show((setState, close, context) {
    updateCanSubmit() {
      canSubmit = p0.text.trim().isNotEmpty || p1.text.trim().isNotEmpty;
    }

    submit() async {
      if (!canSubmit) {
        return;
      }
      setState(() {
        errMsg0 = "";
        errMsg1 = "";
      });
      final pass = p0.text.trim();
      if (pass.isNotEmpty) {
        final Iterable violations = rules.where((r) => !r.validate(pass));
        if (violations.isNotEmpty) {
          setState(() {
            errMsg0 =
                '${translate('Prompt')}: ${violations.map((r) => r.name).join(', ')}';
          });
          return;
        }
      }
      if (p1.text.trim() != pass) {
        setState(() {
          errMsg1 =
              '${translate('Prompt')}: ${translate("The confirmation is not identical.")}';
        });
        return;
      }
      final ok = await bind.mainSetPermanentPasswordWithResult(password: pass);
      if (!ok) {
        setState(() {
          errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
        });
        return;
      }
      if (pass.isNotEmpty) {
        notEmptyCallback?.call();
      }
      close();
    }

    final baseTheme = Theme.of(context);
    const surfaceColor = Color(0xFFFFFFFF);
    const inkColor = Color(0xFF1F2937);
    const text2Color = Color(0xFF4B5563);
    const mutedColor = Color(0xFF6B7280);
    const disabledColor = Color(0xFFA9AEB8);
    const accentColor = Color(0xFFEFB348);
    const onAccentColor = Color(0xFF33250A);
    const accentInkColor = Color(0xFF83622A);
    const accentSoftColor = Color(0x1AEFB348);
    const accentHoverColor = Color(0xFFC4933B);
    const accentPressedColor = Color(0xFFB08433);
    const hairlineColor = Color(0x140F172A);
    const softFillColor = Color(0xFFF3F5F9);
    const hoverWarmColor = Color(0xFFFFF9EF);
    const successDotColor = Color(0xFF16A34A);
    const dangerColor = Color(0xFFDC2626);
    const dangerBgColor = Color(0xFFFEF2F2);

    final secondaryButtonStyle = ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.disabled)
            ? softFillColor
            : surfaceColor,
      ),
      foregroundColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.disabled)
            ? disabledColor
            : inkColor,
      ),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return Colors.transparent;
        if (states.contains(WidgetState.pressed)) return accentSoftColor;
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return hoverWarmColor;
        }
        return Colors.transparent;
      }),
      side: const WidgetStatePropertyAll(
        BorderSide(color: hairlineColor, width: 1),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 13.5, height: 18 / 13.5, fontWeight: FontWeight.w600),
      ),
      iconSize: const WidgetStatePropertyAll(17),
      splashFactory: NoSplash.splashFactory,
    );

    final primaryButtonStyle = ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.disabled)
            ? softFillColor
            : accentColor,
      ),
      foregroundColor: WidgetStateProperty.resolveWith<Color?>(
        (states) => states.contains(WidgetState.disabled)
            ? disabledColor
            : onAccentColor,
      ),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return Colors.transparent;
        if (states.contains(WidgetState.pressed)) return accentPressedColor;
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return accentHoverColor;
        }
        return Colors.transparent;
      }),
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 13.5, height: 18 / 13.5, fontWeight: FontWeight.w600),
      ),
      iconSize: const WidgetStatePropertyAll(17),
      splashFactory: NoSplash.splashFactory,
    );

    final dangerButtonStyle = ButtonStyle(
      backgroundColor: const WidgetStatePropertyAll(surfaceColor),
      foregroundColor: const WidgetStatePropertyAll(dangerColor),
      overlayColor: WidgetStateProperty.resolveWith<Color?>((states) {
        if (states.contains(WidgetState.disabled)) return Colors.transparent;
        if (states.contains(WidgetState.pressed)) return dangerBgColor;
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return dangerBgColor;
        }
        return Colors.transparent;
      }),
      side: const WidgetStatePropertyAll(
        BorderSide(color: Color(0x66DC2626), width: 1),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 16),
      ),
      minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(fontSize: 13.5, height: 18 / 13.5, fontWeight: FontWeight.w600),
      ),
      iconSize: const WidgetStatePropertyAll(17),
      splashFactory: NoSplash.splashFactory,
    );

    ThemeData themeWithButtons(ButtonStyle style) => baseTheme.copyWith(
          outlinedButtonTheme: OutlinedButtonThemeData(style: style),
          elevatedButtonTheme: ElevatedButtonThemeData(style: style),
          textButtonTheme: TextButtonThemeData(style: style),
        );

    InputDecoration passwordDecoration(String label, String? error) =>
        InputDecoration(
          labelText: label,
          labelStyle: const TextStyle(
            fontSize: 13,
            height: 18 / 13,
            color: text2Color,
            fontWeight: FontWeight.w500,
          ),
          floatingLabelStyle: const TextStyle(
            fontSize: 12,
            height: 16 / 12,
            color: accentInkColor,
            fontWeight: FontWeight.w500,
          ),
          errorText: error,
          errorStyle: const TextStyle(
            fontSize: 11.5,
            height: 1.3,
            color: dangerColor,
          ),
          counterStyle: const TextStyle(
            fontSize: 11.5,
            height: 1.3,
            color: mutedColor,
          ),
          filled: true,
          fillColor: surfaceColor,
          isDense: true,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: hairlineColor, width: 1),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: accentColor, width: 1.5),
          ),
          errorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: dangerColor, width: 1),
          ),
          focusedErrorBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(10),
            borderSide: const BorderSide(color: dangerColor, width: 1.5),
          ),
        );

    const fieldTextStyle = TextStyle(
      fontSize: 13,
      height: 18 / 13,
      color: inkColor,
    );

    return _TailDeskPasswordDialogShell(
        title: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text(
              translate("Set Password"),
              style: const TextStyle(
                fontSize: 16,
                height: 22 / 16,
                fontWeight: FontWeight.w600,
                color: inkColor,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 400,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: showStatusTipOnMobile ? 0.0 : 6.0,
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      obscureText: true,
                      style: fieldTextStyle,
                      cursorColor: accentInkColor,
                      decoration: passwordDecoration(
                        translate('Password'),
                        errMsg0.isNotEmpty ? errMsg0 : null,
                      ),
                      controller: p0,
                      autofocus: true,
                      onChanged: (value) {
                        rxPass.value = value.trim();
                        setState(() {
                          errMsg0 = '';
                          updateCanSubmit();
                        });
                      },
                      maxLength: maxLength,
                    ).workaroundFreezeLinuxMint(),
                  ),
                ],
              ),
              Row(
                children: [
                  Expanded(
                    child: Obx(() {
                      final value = rxPass.value;
                      final rawStrength =
                          value.isEmpty ? 0.0 : estimatePasswordStrength(value);
                      final strength =
                          rawStrength.clamp(0.0, 1.0).toDouble();
                      final label = value.isEmpty
                          ? ''
                          : (strength < 0.33
                              ? translate('Weak')
                              : (strength < 0.67
                                  ? translate('Medium')
                                  : translate('Strong')));
                      return Row(
                        children: [
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(2),
                              child: LinearProgressIndicator(
                                value: strength,
                                minHeight: 4,
                                backgroundColor: const Color(0xFFEFF1F5),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  accentColor,
                                ),
                              ),
                            ),
                          ),
                          if (label.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Text(
                                label,
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  height: 1.25,
                                  color: mutedColor,
                                ),
                              ),
                            ),
                        ],
                      );
                    }),
                  ),
                ],
              ).marginOnly(top: 8, bottom: showStatusTipOnMobile ? 4 : 10),
              SizedBox(
                height: showStatusTipOnMobile ? 0.0 : 8.0,
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      obscureText: true,
                      style: fieldTextStyle,
                      cursorColor: accentInkColor,
                      decoration: passwordDecoration(
                        translate('Confirmation'),
                        errMsg1.isNotEmpty ? errMsg1 : null,
                      ),
                      controller: p1,
                      onChanged: (value) {
                        setState(() {
                          errMsg1 = '';
                          updateCanSubmit();
                        });
                      },
                      maxLength: maxLength,
                    ).workaroundFreezeLinuxMint(),
                  ),
                ],
              ),
              if (statusTip.isNotEmpty)
                Row(
                  children: [
                    Icon(
                      Icons.info_outline,
                      color: mutedColor,
                      size: 15,
                    ).marginOnly(right: 6),
                    Expanded(
                        child: Text(
                      statusTip,
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: text2Color,
                      ),
                    ))
                  ],
                ).marginOnly(top: 6, bottom: 2),
              SizedBox(
                height: showStatusTipOnMobile ? 0.0 : 8.0,
              ),
              Obx(() => Wrap(
                    runSpacing: showStatusTipOnMobile ? 4.0 : 8.0,
                    spacing: 12,
                    children: rules.map((e) {
                      final checked = e.validate(rxPass.value.trim());
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: checked
                                  ? successDotColor
                                  : const Color(0xFFD1D5DB),
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            e.name,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.25,
                              fontWeight:
                                  checked ? FontWeight.w500 : FontWeight.w400,
                              color: checked
                                  ? accentInkColor
                                  : mutedColor,
                            ),
                          ),
                        ],
                      );
                    }).toList(),
                  ))
            ],
          ),
        ),
        actions: (() {
          final cancelButton = Theme(
            data: themeWithButtons(secondaryButtonStyle),
            child: dialogButton(
              "Cancel",
              icon: const Icon(Icons.close_rounded),
              onPressed: close,
              isOutline: true,
            ),
          );
          final removeButton = Theme(
            data: themeWithButtons(dangerButtonStyle),
            child: dialogButton(
              "Remove",
              icon: const Icon(Icons.delete_outline_rounded),
              onPressed: () async {
                setState(() {
                  errMsg0 = "";
                  errMsg1 = "";
                });
                final ok =
                    await bind.mainSetPermanentPasswordWithResult(password: "");
                if (!ok) {
                  setState(() {
                    errMsg0 = '${translate('Prompt')}: ${translate("Failed")}';
                  });
                  return;
                }
                close();
              },
              isOutline: true,
            ),
          );
          final okButton = Theme(
            data: themeWithButtons(primaryButtonStyle),
            child: dialogButton(
              "OK",
              icon: const Icon(Icons.done_rounded),
              onPressed: canSubmit ? submit : null,
              buttonStyle: primaryButtonStyle,
            ),
          );
          if (!isDesktop && !isWebDesktop && localPasswordSet) {
            return [
              Align(
                alignment: Alignment.centerRight,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      cancelButton,
                      const SizedBox(width: 4),
                      removeButton,
                      const SizedBox(width: 4),
                      okButton,
                    ],
                  ),
                ),
              ),
            ];
          }
          return [
            cancelButton,
            if (localPasswordSet) removeButton,
            okButton,
          ];
        })(),
        onSubmit: canSubmit ? submit : null,
        onCancel: close,
    );
  });
}
