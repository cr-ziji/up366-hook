// SPDX-License-Identifier: GPL-3.0-or-later

#import "UP366UI.h"
#import "UP366Config.h"
#import "UP366Log.h"
#import "UP366LogFile.h"
#import "UP366Proxy.h"
#import "UP366Timeout.h"
#import "UP366Trust.h"
#import "UP366WebView.h"
#import <UIKit/UIKit.h>
#import <unistd.h>

@class UP366PanelController;
@class UP366Window;

static UP366Window *gWindow;
static UP366PanelController *gController;

// ------------------------------------------------------------------ pass-through window

/// Transparent overlay window: only the floating button and the panel receive touches.
@interface UP366Window : UIWindow
@end

@implementation UP366Window

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    if (hit == self || hit == self.rootViewController.view) return nil;
    return hit;
}

@end

// ------------------------------------------------------------------ panel controller

@interface UP366PanelController : UIViewController <UITextFieldDelegate>

@property (nonatomic, strong) UIView *floatingButton;
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *webviewProxyLabel;
@property (nonatomic, strong) UILabel *webviewStatusLabel;
@property (nonatomic, strong) UILabel *logStatusLabel;
@property (nonatomic, strong) UIView *toastView;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, assign) NSUInteger toastGeneration;

@property (nonatomic, strong) UISwitch *proxySwitch;
@property (nonatomic, strong) UISwitch *trustSwitch;
@property (nonatomic, strong) UISwitch *timeoutSwitch;
@property (nonatomic, strong) UISwitch *webviewSwitch;
@property (nonatomic, strong) UISwitch *logSwitch;
@property (nonatomic, strong) UITextField *hostField;
@property (nonatomic, strong) UITextField *portField;

@property (nonatomic, assign) BOOL buttonPositioned;
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) CGRect buttonStartFrame;

- (void)refresh;
- (void)togglePanel;

@end

@implementation UP366PanelController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];
    [self buildFloatingButton];
    [self buildPanel];
    [self buildToast];
    [self refresh];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    CGFloat height = self.view.bounds.size.height;
    if (width <= 0 || height <= 0) return;

    if (!self.buttonPositioned) {
        CGFloat savedX = [UP366Config floatX:-1];
        CGFloat savedY = [UP366Config floatY:-1];
        if (savedX < 0 || savedY < 0 ||
            savedX > width - 44.0 || savedY > height - 32.0) {
            savedX = width - 44.0 - 12.0;
            savedY = 96.0;
        }
        self.floatingButton.frame = CGRectMake(savedX, savedY, 44.0, 32.0);
        self.buttonPositioned = YES;
    } else {
        CGRect frame = self.floatingButton.frame;
        frame.origin.x = MIN(MAX(0.0, frame.origin.x), MAX(0.0, width - 44.0));
        frame.origin.y = MIN(MAX(0.0, frame.origin.y), MAX(0.0, height - 32.0));
        self.floatingButton.frame = frame;
    }
    if (!self.panel.hidden) [self positionPanel];
}

// ------------------------------------------------------------------ floating button

- (void)buildFloatingButton {
    UIView *button = [[UIView alloc] initWithFrame:CGRectZero];
    button.backgroundColor = [UIColor systemBlueColor];
    button.layer.cornerRadius = 16.0;
    button.layer.shadowColor = [UIColor blackColor].CGColor;
    button.layer.shadowOpacity = 0.28;
    button.layer.shadowRadius = 4.0;
    button.layer.shadowOffset = CGSizeMake(0.0, 2.0);
    button.isAccessibilityElement = YES;
    button.accessibilityLabel = @"UP366 网络调试";

    UILabel *label = [UILabel new];
    label.text = @"网";
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor whiteColor];
    label.textAlignment = NSTextAlignmentCenter;
    label.userInteractionEnabled = NO;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [button addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.centerXAnchor constraintEqualToAnchor:button.centerXAnchor],
        [label.centerYAnchor constraintEqualToAnchor:button.centerYAnchor]
    ]];

    UIPanGestureRecognizer *pan =
        [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    pan.minimumNumberOfTouches = 1;
    pan.maximumNumberOfTouches = 1;
    [button addGestureRecognizer:pan];

    UITapGestureRecognizer *tap =
        [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTap:)];
    [tap requireGestureRecognizerToFail:pan];
    [button addGestureRecognizer:tap];

    self.floatingButton = button;
    [self.view addSubview:button];
}

- (void)handleTap:(UITapGestureRecognizer *)recognizer {
    [self togglePanel];
}

- (void)handlePan:(UIPanGestureRecognizer *)pan {
    CGPoint translation = [pan translationInView:self.view];
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.buttonStartFrame = self.floatingButton.frame;
        self.dragging = NO;
    } else if (pan.state == UIGestureRecognizerStateChanged) {
        if (!self.dragging &&
            (fabs(translation.x) > 4.0 || fabs(translation.y) > 4.0)) {
            self.dragging = YES;
        }
        if (self.dragging) {
            CGFloat width = self.view.bounds.size.width;
            CGFloat height = self.view.bounds.size.height;
            CGRect frame = self.buttonStartFrame;
            frame.origin.x += translation.x;
            frame.origin.y += translation.y;
            frame.origin.x = MIN(MAX(0.0, frame.origin.x), MAX(0.0, width - frame.size.width));
            frame.origin.y = MIN(MAX(0.0, frame.origin.y), MAX(0.0, height - frame.size.height));
            self.floatingButton.frame = frame;
            if (!self.panel.hidden) [self positionPanel];
        }
    } else if (pan.state == UIGestureRecognizerStateEnded ||
               pan.state == UIGestureRecognizerStateCancelled) {
        if (self.dragging) {
            [UP366Config setFloatX:self.floatingButton.frame.origin.x
                                 y:self.floatingButton.frame.origin.y];
            if (!self.panel.hidden) [self positionPanel];
        }
        self.dragging = NO;
    }
}

- (void)positionPanel {
    CGFloat width = MIN(340.0, MAX(220.0, self.view.bounds.size.width - 24.0));
    CGFloat availableHeight = self.view.bounds.size.height - 24.0;
    CGFloat height = MIN(560.0, availableHeight);
    if (height < 240.0) height = MAX(160.0, availableHeight);

    CGRect button = self.floatingButton.frame;
    CGFloat gap = 6.0;
    CGFloat x = MIN(MAX(8.0, button.origin.x),
                    MAX(8.0, self.view.bounds.size.width - width - 8.0));
    CGFloat below = CGRectGetMaxY(button) + gap;
    CGFloat y = below;
    if (y + height > self.view.bounds.size.height - 8.0) {
        CGFloat above = button.origin.y - gap - height;
        if (above >= 8.0) y = above;
    }
    y = MIN(MAX(8.0, y),
            MAX(8.0, self.view.bounds.size.height - height - 8.0));
    self.panel.frame = CGRectMake(x, y, width, height);
}

- (void)togglePanel {
    if (self.panel.hidden) {
        [self refresh];
        [self positionPanel];
        self.panel.hidden = NO;
        [self.view bringSubviewToFront:self.panel];
        [self.view bringSubviewToFront:self.floatingButton];
    } else {
        self.panel.hidden = YES;
    }
}

// ------------------------------------------------------------------ panel shell

- (void)buildPanel {
    UIView *panel = [[UIView alloc] initWithFrame:CGRectZero];
    panel.backgroundColor = [UIColor secondarySystemBackgroundColor];
    panel.layer.cornerRadius = 12.0;
    panel.clipsToBounds = YES;
    panel.hidden = YES;
    self.panel = panel;
    [self.view addSubview:panel];

    UIView *header = [UIView new];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:header];

    UIStackView *titles = [[UIStackView alloc] init];
    titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 1.0;

    UILabel *title = [UILabel new];
    title.text = @"UP366 网络调试";
    title.font = [UIFont systemFontOfSize:14.0 weight:UIFontWeightSemibold];
    title.textColor = [UIColor labelColor];
    [titles addArrangedSubview:title];

    self.statusLabel = [UILabel new];
    self.statusLabel.text = @"正在查询…";
    self.statusLabel.font = [UIFont systemFontOfSize:11.0];
    self.statusLabel.textColor = [UIColor secondaryLabelColor];
    self.statusLabel.numberOfLines = 0;
    [titles addArrangedSubview:self.statusLabel];

    UIButton *refresh = [self smallButtonWithTitle:@"刷新"
                                           action:@selector(refreshTapped:)];
    UIButton *collapse = [self smallButtonWithTitle:@"收起"
                                             action:@selector(collapseTapped:)];
    (void)collapse;
    UIStackView *headerRow = [[UIStackView alloc] initWithArrangedSubviews:
        @[titles, refresh, collapse]];
    headerRow.axis = UILayoutConstraintAxisHorizontal;
    headerRow.alignment = UIStackViewAlignmentCenter;
    headerRow.spacing = 6.0;
    headerRow.translatesAutoresizingMaskIntoConstraints = NO;
    [titles setContentHuggingPriority:UILayoutPriorityDefaultLow
                              forAxis:UILayoutConstraintAxisHorizontal];
    [header addSubview:headerRow];

    UIView *separator = [UIView new];
    separator.backgroundColor = [UIColor separatorColor];
    separator.translatesAutoresizingMaskIntoConstraints = NO;
    [panel addSubview:separator];

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    [panel addSubview:scroll];

    UIStackView *content = [self buildContent];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:content];

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor constraintEqualToAnchor:panel.topAnchor],
        [header.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],

        [headerRow.topAnchor constraintEqualToAnchor:header.topAnchor constant:8.0],
        [headerRow.leadingAnchor constraintEqualToAnchor:header.leadingAnchor constant:12.0],
        [headerRow.trailingAnchor constraintEqualToAnchor:header.trailingAnchor constant:-8.0],
        [headerRow.bottomAnchor constraintEqualToAnchor:header.bottomAnchor constant:-8.0],

        [separator.topAnchor constraintEqualToAnchor:header.bottomAnchor],
        [separator.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [separator.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [separator.heightAnchor constraintEqualToConstant:1.0],

        [scroll.topAnchor constraintEqualToAnchor:separator.bottomAnchor],
        [scroll.leadingAnchor constraintEqualToAnchor:panel.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:panel.trailingAnchor],
        [scroll.bottomAnchor constraintEqualToAnchor:panel.bottomAnchor],

        [content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:4.0],
        [content.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:12.0],
        [content.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-12.0],
        [content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-12.0],
        [content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-24.0]
    ]];
}

- (void)buildToast {
    UIView *toast = [UIView new];
    toast.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.84];
    toast.layer.cornerRadius = 10.0;
    toast.hidden = YES;
    toast.translatesAutoresizingMaskIntoConstraints = NO;
    toast.userInteractionEnabled = NO;

    UILabel *label = [UILabel new];
    label.font = [UIFont systemFontOfSize:12.0];
    label.textColor = [UIColor whiteColor];
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [toast addSubview:label];

    [self.view addSubview:toast];
    [NSLayoutConstraint activateConstraints:@[
        [label.topAnchor constraintEqualToAnchor:toast.topAnchor constant:8.0],
        [label.leadingAnchor constraintEqualToAnchor:toast.leadingAnchor constant:12.0],
        [label.trailingAnchor constraintEqualToAnchor:toast.trailingAnchor constant:-12.0],
        [label.bottomAnchor constraintEqualToAnchor:toast.bottomAnchor constant:-8.0],
        [toast.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [toast.bottomAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor
                                           constant:-24.0],
        [toast.widthAnchor constraintLessThanOrEqualToAnchor:self.view.widthAnchor constant:-32.0]
    ]];
    self.toastView = toast;
    self.toastLabel = label;
}

// ------------------------------------------------------------------ content

- (UIStackView *)buildContent {
    UIStackView *content = [[UIStackView alloc] init];
    content.axis = UILayoutConstraintAxisVertical;
    content.alignment = UIStackViewAlignmentFill;
    content.spacing = 8.0;

    // ---------------------------------------------------------------- proxy
    [content addArrangedSubview:[self captionView:@"应用全局代理"]];

    self.proxySwitch = [self toggleWithAction:@selector(proxySwitchChanged:)];
    [content addArrangedSubview:[self switchRow:self.proxySwitch
                                           text:@"启用代理（URLSession / CFNetwork）"]];

    [content addArrangedSubview:[self captionView:@"代理主机"]];
    self.hostField = [self fieldWithPlaceholder:@"例如 127.0.0.1 或 http://127.0.0.1:8080"];
    [content addArrangedSubview:self.hostField];

    [content addArrangedSubview:[self captionView:@"代理端口"]];
    self.portField = [self fieldWithPlaceholder:@"例如 8080"];
    self.portField.keyboardType = UIKeyboardTypeNumberPad;
    [content addArrangedSubview:self.portField];

    UIButton *applyProxy = [self smallButtonWithTitle:@"应用代理"
                                               action:@selector(applyProxyTapped:)];
    [content addArrangedSubview:applyProxy];

    self.webviewProxyLabel = [self detailLabel:@""];
    [content addArrangedSubview:self.webviewProxyLabel];

    // ---------------------------------------------------------------- trust
    [content addArrangedSubview:[self captionView:@"HTTPS 抓包"]];
    self.trustSwitch = [self toggleWithAction:@selector(trustSwitchChanged:)];
    [content addArrangedSubview:[self switchRow:self.trustSwitch
                                           text:@"信任全部证书（跳过校验，仅用于抓包测试）"]];
    [content addArrangedSubview:[self detailLabel:
        @"开启后放行任意证书与主机名，覆盖 URLSession、NSURLConnection、WKWebView 以及 "
        @"SecTrustEvaluate* 校验。仅用于验证代理/抓包是否生效，测试完请关闭。"
        @"系统浏览器和其他 App 不受影响。"]];

    // ---------------------------------------------------------------- download
    [content addArrangedSubview:[self captionView:@"大文件下载"]];
    self.timeoutSwitch = [self toggleWithAction:@selector(timeoutSwitchChanged:)];
    [content addArrangedSubview:[self switchRow:self.timeoutSwitch
                                           text:@"下载不超时（慢速下载保护）"]];
    [content addArrangedSubview:[self detailLabel:
        @"仅对下载类请求生效：下载连接最多等 3 分钟，开始传输后 10 分钟收不到任何数据"
        @"才判定断线；慢速但持续的下载不会被打断。其他请求仍按应用默认超时处理。"]];

    // ---------------------------------------------------------------- webview
    [content addArrangedSubview:[self captionView:@"WebView 调试"]];
    self.webviewSwitch = [self toggleWithAction:@selector(webviewSwitchChanged:)];
    [content addArrangedSubview:[self switchRow:self.webviewSwitch
                                           text:@"开启 WebView 调试（Safari 网页检查器）"]];
    self.webviewStatusLabel = [self detailLabel:@""];
    [content addArrangedSubview:self.webviewStatusLabel];

    UIButton *copyHint = [self smallButtonWithTitle:@"复制 Safari 调试说明"
                                            action:@selector(copyDebugHint:)];
    [content addArrangedSubview:copyHint];

    // ---------------------------------------------------------------- log
    [content addArrangedSubview:[self captionView:@"日志"]];
    self.logSwitch = [self toggleWithAction:@selector(logSwitchChanged:)];
    [content addArrangedSubview:[self switchRow:self.logSwitch
                                           text:@"写日志文件（可选）"]];
    self.logStatusLabel = [self detailLabel:@""];
    [content addArrangedSubview:self.logStatusLabel];

    UIButton *copyLog = [self smallButtonWithTitle:@"复制日志文件路径"
                                           action:@selector(copyLogPath:)];
    [content addArrangedSubview:copyLog];

    [content addArrangedSubview:[self detailLabel:
        @"日志为脱敏 NDJSON，仅写入天学网沙盒 Documents/up366/logs/。"
        @"清除 App 数据会一并删除。"]];

    return content;
}

- (UIView *)captionView:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightSemibold];
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;

    UIStackView *wrapper = [[UIStackView alloc] initWithArrangedSubviews:@[label]];
    wrapper.axis = UILayoutConstraintAxisVertical;
    wrapper.layoutMargins = UIEdgeInsetsMake(8.0, 0.0, 0.0, 0.0);
    wrapper.layoutMarginsRelativeArrangement = YES;
    return wrapper;
}

- (UILabel *)detailLabel:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:11.0];
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    return label;
}

- (UIView *)switchRow:(UISwitch *)toggle text:(NSString *)text {
    UILabel *label = [UILabel new];
    label.text = text;
    label.font = [UIFont systemFontOfSize:12.0];
    label.textColor = [UIColor labelColor];
    label.numberOfLines = 0;
    [label setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                           forAxis:UILayoutConstraintAxisHorizontal];
    [toggle setContentHuggingPriority:UILayoutPriorityRequired
                              forAxis:UILayoutConstraintAxisHorizontal];

    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[label, toggle]];
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 8.0;
    return row;
}

- (UISwitch *)toggleWithAction:(SEL)action {
    UISwitch *toggle = [UISwitch new];
    toggle.onTintColor = [UIColor systemBlueColor];
    [toggle addTarget:self action:action forControlEvents:UIControlEventValueChanged];
    return toggle;
}

- (UITextField *)fieldWithPlaceholder:(NSString *)placeholder {
    UITextField *field = [UITextField new];
    field.font = [UIFont systemFontOfSize:13.0];
    field.textColor = [UIColor labelColor];
    field.placeholder = placeholder;
    field.backgroundColor = [UIColor tertiarySystemBackgroundColor];
    field.layer.cornerRadius = 8.0;
    field.clearButtonMode = UITextFieldViewModeWhileEditing;
    field.autocorrectionType = UITextAutocorrectionTypeNo;
    field.autocapitalizationType = UITextAutocapitalizationTypeNone;
    field.delegate = self;
    field.translatesAutoresizingMaskIntoConstraints = NO;
    field.leftView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 8.0, 1.0)];
    field.leftViewMode = UITextFieldViewModeAlways;
    field.rightView = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, 8.0, 1.0)];
    field.rightViewMode = UITextFieldViewModeAlways;
    [field.heightAnchor constraintEqualToConstant:34.0].active = YES;
    return field;
}

- (UIButton *)smallButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor labelColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:12.0 weight:UIFontWeightMedium];
    button.backgroundColor = [UIColor tertiarySystemBackgroundColor];
    button.layer.cornerRadius = 8.0;
    button.contentEdgeInsets = UIEdgeInsetsMake(7.0, 10.0, 7.0, 10.0);
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

// ------------------------------------------------------------------ actions

- (void)refreshTapped:(UIButton *)sender {
    [self refresh];
    [self showToast:@"已刷新"];
}

- (void)collapseTapped:(UIButton *)sender {
    self.panel.hidden = YES;
}

- (void)proxySwitchChanged:(UISwitch *)sender {
    if (sender.isOn) {
        [self applyProxySettings];
        return;
    }
    [self persistProxyHostPort];
    [UP366Config setProxyEnabled:NO];
    [UP366Proxy applyEnabled:NO host:@"" port:0];
    [UP366WebView applyProxyEnabled:NO host:@"" port:0];
    [self showToast:@"代理已关闭（新请求立即直连）"];
    [self refresh];
}

- (void)applyProxyTapped:(UIButton *)sender {
    [self applyProxySettings];
}

- (void)applyProxySettings {
    NSString *host = [self.hostField.text ?: @"" stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *portText = [self.portField.text ?: @"" stringByTrimmingCharactersInSet:
                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger port = portText.length > 0 ? portText.integerValue : 0;

    // Accept "http://127.0.0.1:7897/", "127.0.0.1:7897" or a bare host; :port wins.
    NSRange scheme = [host rangeOfString:@"://"];
    if (scheme.location != NSNotFound) host = [host substringFromIndex:NSMaxRange(scheme)];
    NSRange slash = [host rangeOfString:@"/"];
    if (slash.location != NSNotFound) host = [host substringToIndex:slash.location];
    if (host.length > 0 && ![host hasPrefix:@"["]) {
        NSRange colon = [host rangeOfString:@":" options:NSBackwardsSearch];
        if (colon.location != NSNotFound && colon.location > 0) {
            NSString *tail = [host substringFromIndex:colon.location + 1];
            NSCharacterSet *nonDigits =
                [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
            if (tail.length > 0 && tail.length <= 5 &&
                [tail rangeOfCharacterFromSet:nonDigits].location == NSNotFound) {
                NSInteger embedded = tail.integerValue;
                if (embedded > 0 && embedded <= 65535) {
                    port = embedded;
                    host = [host substringToIndex:colon.location];
                }
            }
        }
    }
    host = [host stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];

    BOOL enabled = self.proxySwitch.isOn;
    BOOL valid = host.length > 0 && port > 0 && port <= 65535;
    if (enabled && !valid) {
        self.proxySwitch.on = NO;
        [UP366Config setProxyEnabled:NO];
        [UP366Proxy applyEnabled:NO host:@"" port:0];
        [UP366WebView applyProxyEnabled:NO host:@"" port:0];
        [self showToast:@"请填写有效的代理主机与端口（1-65535）"];
        [self refresh];
        return;
    }

    self.hostField.text = host;
    self.portField.text = port > 0 ? [NSString stringWithFormat:@"%ld", (long)port] : @"";
    [UP366Config setProxyHost:host];
    [UP366Config setProxyPort:port];
    [UP366Config setProxyEnabled:enabled];
    [UP366Proxy applyEnabled:enabled host:host port:port];
    [UP366WebView applyProxyEnabled:enabled host:host port:port];

    [self showToast:enabled
        ? [NSString stringWithFormat:@"代理已应用：%@:%ld（新请求立即生效）",
           host, (long)port]
        : @"代理已关闭（新请求立即直连）"];
    [self refresh];
}

- (void)persistProxyHostPort {
    NSString *host = [self.hostField.text ?: @"" stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSInteger port = self.portField.text.length > 0 ? self.portField.text.integerValue : 0;
    if (host.length > 0) [UP366Config setProxyHost:host];
    if (port > 0) [UP366Config setProxyPort:port];
}

- (void)trustSwitchChanged:(UISwitch *)sender {
    [UP366Trust setEnabled:sender.isOn];
    [UP366WebView refreshAll];
    [self showToast:sender.isOn
        ? @"已开启：所有证书放行；建议重启 App 以覆盖已创建的客户端"
        : @"已关闭：恢复系统证书校验"];
    [self refresh];
}

- (void)timeoutSwitchChanged:(UISwitch *)sender {
    [UP366Config setNoNetworkTimeout:sender.isOn];
    [self showToast:sender.isOn
        ? @"已开启：下载类请求不再因慢速网络中断"
        : @"已关闭：使用应用默认超时"];
    [self refresh];
}

- (void)webviewSwitchChanged:(UISwitch *)sender {
    [UP366WebView setDebugEnabled:sender.isOn];
    [self showToast:sender.isOn
        ? @"已开启：使用 Safari 网页检查器连接"
        : @"已关闭 WebView 调试"];
    [self refresh];
}

- (void)logSwitchChanged:(UISwitch *)sender {
    [UP366Config setLogFile:sender.isOn];
    if (sender.isOn) {
        [UP366LogFile start];
        [UP366LogFile announce];
        NSString *path = [UP366LogFile path];
        [self showToast:path.length > 0
            ? [NSString stringWithFormat:@"日志写入：%@", path]
            : [NSString stringWithFormat:@"日志不可用：%@", [UP366LogFile reason]]];
    } else {
        [self showToast:@"已关闭日志文件"];
    }
    [self refresh];
}

- (void)copyDebugHint:(UIButton *)sender {
    [self copyToPasteboard:[UP366WebView debugHint]];
}

- (void)copyLogPath:(UIButton *)sender {
    NSString *path = [UP366LogFile path];
    [self copyToPasteboard:path.length > 0 ? path : [UP366LogFile reason]];
}

- (void)copyToPasteboard:(NSString *)text {
    @try {
        [UIPasteboard generalPasteboard].string = text ?: @"";
        [self showToast:@"已复制"];
    } @catch (NSException *exception) {
        [self showToast:@"复制失败"];
    }
}

// ------------------------------------------------------------------ refresh

- (void)refresh {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self refresh];
        });
        return;
    }
    self.statusLabel.text = [NSString stringWithFormat:@"Hook 就绪 · pid=%d · iOS %@",
                             getpid(), [UIDevice currentDevice].systemVersion];

    if (self.hostField.text.length == 0) self.hostField.text = [UP366Config proxyHost];
    if (self.portField.text.length == 0) {
        NSInteger port = [UP366Config proxyPort];
        if (port > 0) self.portField.text = [NSString stringWithFormat:@"%ld", (long)port];
    }

    self.proxySwitch.on = [UP366Config proxyEnabled];
    self.trustSwitch.on = [UP366Trust isEnabled];
    self.timeoutSwitch.on = [UP366Timeout isEnabled];
    self.webviewSwitch.on = [UP366Config webviewDebugEnabled];
    self.logSwitch.on = [UP366Config logFile];

    self.webviewProxyLabel.text =
        [NSString stringWithFormat:@"WebView 代理：%@", [UP366WebView proxyStatusText]];
    self.webviewStatusLabel.text = [UP366WebView debugStatusText];

    BOOL logEnabled = [UP366Config logFile];
    NSString *path = [UP366LogFile path];
    if (!logEnabled) {
        self.logStatusLabel.text = path.length > 0
            ? [NSString stringWithFormat:@"未开启（路径预览）\n%@", path]
            : @"未开启";
    } else {
        self.logStatusLabel.text = path.length > 0
            ? path
            : [NSString stringWithFormat:@"不可用：%@", [UP366LogFile reason]];
    }
}

// ------------------------------------------------------------------ toast

- (void)showToast:(NSString *)message {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showToast:message];
        });
        return;
    }
    if (message.length == 0) return;
    NSUInteger generation = ++self.toastGeneration;
    self.toastLabel.text = message;
    self.toastView.hidden = NO;
    self.toastView.alpha = 0.0;
    [UIView animateWithDuration:0.15 animations:^{
        self.toastView.alpha = 1.0;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.25
                              delay:1.8
                            options:UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            self.toastView.alpha = 0.0;
        } completion:^(BOOL done) {
            if (generation == self.toastGeneration) self.toastView.hidden = YES;
        }];
    }];
}

// ------------------------------------------------------------------ text field

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end

// ------------------------------------------------------------------ install / attach

@implementation UP366UI

+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
            [center addObserver:self
                       selector:@selector(attachIfNeeded:)
                           name:UIApplicationDidFinishLaunchingNotification
                         object:nil];
            [center addObserver:self
                       selector:@selector(attachIfNeeded:)
                           name:UIApplicationDidBecomeActiveNotification
                         object:nil];
            [center addObserver:self
                       selector:@selector(attachIfNeeded:)
                           name:UISceneDidActivateNotification
                         object:nil];
            [self attachIfNeeded:nil];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self attachIfNeeded:nil];
            });
        });
    });
}

+ (void)refresh {
    void (^block)(void) = ^{
        [self attachIfNeeded:nil];
        [gController refresh];
    };
    if ([NSThread isMainThread]) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

+ (UIWindowScene *)activeScene {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]]) continue;
        UIWindowScene *windowScene = (UIWindowScene *)scene;
        if (windowScene.activationState == UISceneActivationStateForegroundActive) {
            return windowScene;
        }
        if (fallback == nil &&
            windowScene.activationState != UISceneActivationStateUnattached) {
            fallback = windowScene;
        }
    }
    return fallback;
}

+ (void)attachIfNeeded:(NSNotification *)note {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [self attachIfNeeded:note];
        });
        return;
    }
    UIWindowScene *scene = [self activeScene];
    if (gWindow != nil && gController != nil) {
        if (scene != nil && gWindow.windowScene != scene) {
            gWindow.windowScene = scene;
            gWindow.hidden = NO;
        }
        return;
    }

    UP366PanelController *controller = [UP366PanelController new];
    UP366Window *window = scene != nil
        ? [[UP366Window alloc] initWithWindowScene:scene]
        : [[UP366Window alloc] initWithFrame:[UIScreen mainScreen].bounds];
    window.windowLevel = UIWindowLevelAlert + 100.0;
    window.backgroundColor = [UIColor clearColor];
    window.rootViewController = controller;
    window.hidden = NO;
    gWindow = window;
    gController = controller;
    UP366LogEvent(@"ui_attached", @{
        @"scene": scene != nil ? @"window_scene" : @"legacy_window"
    });
}

@end
