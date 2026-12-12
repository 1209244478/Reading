package com.wrz.reading.common;

import android.app.Activity;
import android.content.Context;
import android.text.TextUtils;
import android.widget.TextView;
import com.google.android.material.textfield.TextInputEditText;
import com.google.android.material.textfield.TextInputLayout;
import com.wrz.reading.coreui.R;

/** 通用对话框：从 DialogHelper 提取 wheel 所需的通用方法，供 feature 模块复用。 */
public final class WheelDialogHelper {
    private WheelDialogHelper() {}

public interface TextInputCallback {
        void onConfirm(String text);
    }
public static void showConfirmDialog(Activity activity, String title, String message,
                                         final Runnable onConfirm) {
        if (activity == null || activity.isFinishing() || activity.isDestroyed()) return;

        new BaseDialog(activity) {
            @Override
            public int getLayoutId() {
                return R.layout.dialog_confirm;
            }

            @Override
            public void initView() {
                this.setText(R.id.dialog_title, title);
                this.setText(R.id.dialog_subtitle, message);
                this.setText(R.id.btn_confirm, getContext().getString(R.string.btn_confirm));

                this.setClick(R.id.btn_cancel, v -> this.dismiss());

                this.setClick(R.id.btn_confirm, v -> {this.dismiss();
                    if (onConfirm != null) onConfirm.run();});
            }
        }.show();
    }
public static void showConfirmDialog(Context activity, String title, String message,
                                         final Runnable onConfirm) {
        if (activity == null) return;

        new BaseDialog(activity) {
            @Override
            public int getLayoutId() {
                return R.layout.dialog_confirm;
            }

            @Override
            public void initView() {
                this.setText(R.id.dialog_title, title);
                this.setText(R.id.dialog_subtitle, message);
                this.setText(R.id.btn_confirm, getContext().getString(R.string.btn_confirm));

                this.setClick(R.id.btn_cancel, v -> this.dismiss());

                this.setClick(R.id.btn_confirm, v -> {this.dismiss();
                    if (onConfirm != null) onConfirm.run();});
            }
        }.show();
    }
public static void showTextInputDialog(Activity activity, String title, String subtitle,
                                           String confirmText, String initialText,
                                           final TextInputCallback callback) {
        if (activity == null || activity.isFinishing() || activity.isDestroyed()) return;

        new BaseDialog(activity) {
            @Override
            public int getLayoutId() {
                return R.layout.dialog_create_collection;
            }

            @Override
            public void initView() {
                TextView dialog_title = findId(R.id.dialog_title);
                TextView dialog_subtitle = findId(R.id.dialog_subtitle);

                TextView btn_confirm = findId(R.id.btn_confirm);
                setClick(R.id.btn_cancel, v -> this.dismiss());

                TextInputLayout collection_name_layout = findId(R.id.collection_name_layout);
                TextInputEditText et_collection_name = findId(R.id.et_collection_name);
                // 电视端：输入框容器接收遥控器焦点，按 OK 才唤起输入法
                TvInputHelper.bind(et_collection_name, collection_name_layout);

                if (title != null) setText(dialog_title, title);
                if (subtitle != null) setText(dialog_subtitle, subtitle);
                if (confirmText != null) setText(btn_confirm, confirmText);
                if (!TextUtils.isEmpty(initialText)) {
                    et_collection_name.setText(initialText);
                    et_collection_name.setSelection(initialText.length());
                }

                setClick(btn_confirm, v -> {
                    String text = !TextUtils.isEmpty(et_collection_name.getText()) ? et_collection_name.getText().toString().trim() : "";
                    if (text.isEmpty()) {
                        collection_name_layout.setError(parentView.getContext().getString(R.string.name_should_not_empty));
                        return;
                    }
                    if (callback != null) callback.onConfirm(text);
                    this.dismiss();
                });
            }
        }.show();
    }
}
